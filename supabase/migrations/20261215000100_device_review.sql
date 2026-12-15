-- Preserve the original approval snapshot and keep proposed files separate.
create policy vehicle_change_upload on storage.objects for insert to authenticated
with check(bucket_id='driver-documents' and (storage.foldername(name))[1]=(select auth.uid())::text
 and (storage.foldername(name))[2]='changes'
 and exists(select 1 from public.driver_profiles d where d.user_id=(select auth.uid()) and d.verification_status='approved'));

create function public.request_vehicle_change(category bigint, registration text, make text, model text, colour text, files jsonb, insurance_until date)
returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); old_id bigint; cat text; doc text; req uuid;
begin
 select d.vehicle_category_id into old_id from public.driver_profiles d join public.profiles p on p.id=d.user_id
 where d.user_id=u and d.verification_status='approved' and p.account_status='active' for update;
 if not found or category is not distinct from old_id then raise exception 'Choose a different vehicle'; end if;
 select name into cat from public.vehicle_categories where id=category and is_active;
 registration:=upper(regexp_replace(registration,'[ -]','','g'));
 if cat is null or coalesce(registration,'') !~ '^[A-Z0-9]{6,15}$' or
 length(btrim(coalesce(make,''))) not between 1 and 60 or length(btrim(coalesce(model,''))) not between 1 and 60 or
 length(btrim(coalesce(colour,''))) not between 1 and 40 or insurance_until is null or insurance_until<=current_date or
 jsonb_typeof(files) is distinct from 'object' or files-'vehicle_rc'-'insurance'<>'{}'::jsonb then raise exception 'Invalid vehicle submission';end if;
 foreach doc in array array['vehicle_rc','insurance'] loop
  if not exists(select 1 from storage.objects where bucket_id='driver-documents' and name=files->>doc
   and name like u::text||'/changes/'||doc||'/%' and owner_id=u::text
   and metadata->>'mimetype' in ('image/jpeg','image/png','application/pdf')
   and (metadata->>'size')::bigint between 1 and 5242880) then raise exception 'Check document upload';end if;
 end loop;
 insert into public.driver_change_requests(driver_id,original,proposed)
 values(u,dispatch_private.driver_fields(u),jsonb_build_object('previous_category_id',old_id,
 'previous_category',(select name from public.vehicle_categories where id=old_id),
 'vehicle_category_id',category,'vehicle_category',cat,'vehicle_registration',registration,
 'vehicle_make',make,'vehicle_model',model,'vehicle_color',colour,'files',files,'insurance_until',insurance_until))
 returning id into req;
 return req;
end $$;
revoke all on function public.request_vehicle_change from public,anon;
grant execute on function public.request_vehicle_change to authenticated;

create function dispatch_private.apply_vehicle_change() returns trigger language plpgsql set search_path='' as $$
declare v jsonb:=old.proposed; doc text;
begin
 if old.status<>'pending' or new.status<>'approved' or not v?'vehicle_category_id' then return new;end if;
 if not exists(select 1 from public.vehicle_categories where is_active and id=(v->>'vehicle_category_id')::bigint)
 or (v->>'insurance_until')::date<=current_date or exists(select 1 from public.rides where driver_id=old.driver_id and status in ('accepted','driver_arriving','arrived','in_progress'))
 then raise exception 'Vehicle change blocked';end if;
 update public.driver_profiles set vehicle_category_id=(v->>'vehicle_category_id')::bigint
 where user_id=old.driver_id and availability_status='offline' and vehicle_category_id=(v->>'previous_category_id')::bigint;
 if not found then raise exception 'Driver changed';end if;
 foreach doc in array array['vehicle_rc','insurance'] loop
   if not exists(select 1 from storage.objects where bucket_id='driver-documents' and name=v->'files'->>doc)
    then raise exception 'Missing document';end if;
   update public.driver_documents set verification_status='expired' where driver_id=old.driver_id and document_type=doc and verification_status='approved';
   insert into public.driver_documents(driver_id,document_type,storage_bucket,object_path,verification_status,reviewed_by,reviewed_at,expires_at)
   values(old.driver_id,doc,'driver-documents',v->'files'->>doc,'approved',new.reviewed_by,now(),
     case when doc='insurance' then (v->>'insurance_until')::date end);
 end loop;
 update public.ride_offers set status='withdrawn',responded_at=now() where driver_id=old.driver_id and status='pending';
 return new;
end $$;
revoke all on function dispatch_private.apply_vehicle_change from public,anon,authenticated;
create trigger vehicle_review before update of status on public.driver_change_requests for each row execute function dispatch_private.apply_vehicle_change();

create function public.cancel_driver_with_reason(p_ride uuid,p_driver uuid,p_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare stage text; result jsonb;
begin
 select status into stage from public.rides where id=p_ride and driver_id=p_driver for update;
 if not found or stage not in ('accepted','driver_arriving','arrived') or p_reason is null or
 not (p_reason in ('Vehicle issue','Emergency','Safety concern','Customer requested cancellation','Driver cancelled')
 or (p_reason='Customer no-show' and stage='arrived') or (p_reason='Cannot reach pickup' and stage<>'arrived'))
 then raise exception 'Refresh the ride and choose a valid reason';end if;
 result:=public.driver_ride_transition(p_ride,p_driver,'cancel',null);
 if result->>'ok'='true' then
   update public.rides set cancellation_reason=p_reason where id=p_ride;
   update public.ride_events set details=details||jsonb_build_object('actor','driver','reason',p_reason,'at',now(),'fare_impact',0)
    where ride_id=p_ride and event_type='driver_cancelled' and actor_user_id=p_driver;
 end if;
 return result;
end $$;
revoke all on function public.cancel_driver_with_reason from public,anon,authenticated;
grant execute on function public.cancel_driver_with_reason to service_role;

create table dispatch_private.account_cleanup(
 user_id uuid primary key, paths text[] not null, created_at timestamptz not null default now());
revoke all on dispatch_private.account_cleanup from public,anon,authenticated;
create function public.close_ride_account(p_user uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare paths text[];
begin
 perform 1 from public.profiles where id=p_user for update;
 if not found or exists(select 1 from public.user_roles where user_id=p_user and role::text='admin') then raise exception 'Account not eligible';end if;
 perform 1 from public.driver_profiles where user_id=p_user for update;
 if exists(select 1 from public.rides where (customer_id=p_user or driver_id=p_user)
 and status in ('requested','searching','offered','accepted','driver_arriving','arrived','in_progress'))
 or exists(select 1 from public.ride_chain_offers where driver_id=p_user and status='preaccepted' and expires_at>now())
 then raise exception 'ACTIVE_RIDE_EXISTS';end if;
 select coalesce(array_agg(name),'{}') into paths from storage.objects where bucket_id='driver-documents' and name like p_user::text||'/%';
 insert into dispatch_private.account_cleanup values(p_user,paths,now()) on conflict do nothing;
 update public.ride_offers set status='withdrawn',responded_at=now() where driver_id=p_user and status='pending';
 update public.driver_profiles set availability_status='offline',verification_status='suspended',active_pincode_id=null,
  vehicle_registration=null,vehicle_make=null,vehicle_color=null,vehicle_model=null where user_id=p_user;
 delete from public.driver_locations where driver_id=p_user;
 delete from public.driver_documents where driver_id=p_user;
 delete from public.driver_change_requests where driver_id=p_user;
 delete from public.device_push_tokens where user_id=p_user;
 update public.profiles set account_status='deleted',phone_e164=null,avatar_url=null,full_name=null where id=p_user;
 return jsonb_build_object('paths',paths);
end $$;
revoke all on function public.close_ride_account from public,anon,authenticated;
grant execute on function public.close_ride_account to service_role;
create table dispatch_private.cleanup_key as select gen_random_uuid() as secret;
revoke all on dispatch_private.cleanup_key from public,anon,authenticated;
create function public.account_cleanup_job(p_user uuid,done boolean,proof text default null) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 if done then delete from dispatch_private.account_cleanup where user_id=p_user; return '{}';end if;
 if not exists(select 1 from dispatch_private.cleanup_key where secret::text=proof) then raise exception 'Invalid worker';end if;
 return (select jsonb_build_object('uid',user_id,'paths',paths) from dispatch_private.account_cleanup
 where created_at<now()-interval '1 minute' order by created_at limit 1);
end $$;
revoke all on function public.account_cleanup_job from public,anon,authenticated;
grant execute on function public.account_cleanup_job to service_role;
create function dispatch_private.retry_cleanup() returns void language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from dispatch_private.account_cleanup) then
 perform net.http_post(url:='https://czbelhtemzklcmssumpc.supabase.co/functions/v1/delete-account',
   headers:=jsonb_build_object('Content-Type','application/json','X-Cleanup',(select secret from dispatch_private.cleanup_key)),
   body:='{}',timeout_milliseconds:=30000);
 end if;
end $$;
revoke all on function dispatch_private.retry_cleanup from public,anon,authenticated;
select cron.schedule('alvzyo-cleanup','*/5 * * * *','select dispatch_private.retry_cleanup()');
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

  if p_reason is null or p_reason not in ('Changed my plans','Booked by mistake','Pickup location is incorrect',
      'Destination is incorrect','Waiting too long for a driver','Fare is higher than expected','Other reason',
      'shared_auto_matching_failed','shared_auto_setup_failed','customer_cancelled','Cannot locate driver')
      or (p_reason='Cannot locate driver' and v_ride.status<>'arrived') then
    raise exception 'Refresh ride and select a cancellation reason';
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
    jsonb_build_object('reason',p_reason,'at',now(),'fare_impact',0,'actor','customer'));

  return jsonb_build_object('ride_id',p_ride_id,'status','cancelled','cancellation_fee',0);
end;
$function$;
revoke all on function public.customer_cancel_ride from public,anon,authenticated;
grant execute on function public.customer_cancel_ride to service_role;
