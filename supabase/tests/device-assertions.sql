do $$
declare d uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); r uuid; req uuid;
 doc text; paths jsonb:='{}'; reason text;
begin
 insert into public.profiles(id,full_name,account_status) values(d,'Test Driver','active'),(a,'Test Admin','active'),(c,'Test Customer','active');
 insert into public.user_roles values(a,'admin');
 insert into public.vehicle_categories values(81,true,'Auto','auto');
 insert into public.driver_profiles(user_id,availability_status,verification_status,vehicle_category_id) values(d,'offline','approved',1);
 perform set_config('test.uid',d::text,true);
 foreach doc in array array['vehicle_rc','insurance'] loop
  paths:=paths||jsonb_build_object(doc,d::text||'/changes/'||doc||'/test.jpg');
  insert into storage.objects values('driver-documents',paths->>doc,d::text,'{"size":120,"mimetype":"image/jpeg"}');
 end loop;
 req:=public.request_vehicle_change(81,'UP00AB1234','Test','Auto','Blue',paths,current_date+30);
 assert (select vehicle_category_id=1 from driver_profiles where user_id=d);
 assert not has_function_privilege('anon','public.set_driver_contact(text)','execute');
 foreach doc in array array['123456789','12345678900','12345a7890',' 123456789',null] loop
   begin
     perform public.set_driver_contact(doc);
     raise exception 'Invalid contact accepted';
   exception when invalid_parameter_value then null; end;
 end loop;
 perform set_config('test.uid',c::text,true);
 begin
   perform public.set_driver_contact('9876543210');
   raise exception 'Non-driver accepted';
 exception when insufficient_privilege then null; end;
 perform set_config('test.uid',d::text,true);
 perform public.set_driver_contact('9876543210');
 perform public.set_driver_contact('9876543211');
 assert (select phone_e164='+919876543211' from profiles where id=d);
 assert (select phone_e164 is null from profiles where id=c);
 assert (select status='pending' from driver_change_requests where id=req);
 perform public.review_driver_change(a,req,'approved');
 assert (select vehicle_category_id=81 from driver_profiles where user_id=d);
 assert (select count(*)=2 from driver_documents where driver_id=d and verification_status='approved');
 select id into req from driver_documents where driver_id=d and document_type='insurance';
 assert public.my_driver_document_path(req)=paths->>'insurance';
 perform set_config('test.uid',c::text,true);
 assert public.my_driver_document_path(req) is null;
 perform set_config('test.uid',d::text,true);
 assert not has_function_privilege('authenticated','public.close_ride_account(uuid)','execute');
 assert not has_function_privilege('authenticated','public.cancel_driver_with_reason(uuid,uuid,text)','execute');
 foreach reason in array array['Changed my plans','Booked by mistake','Pickup location is incorrect','Destination is incorrect','Waiting too long for a driver','Fare is higher than expected','Other reason','Cannot locate driver'] loop
  r:=gen_random_uuid();
  insert into rides(id,customer_id,status) values(r,c,case when reason='Cannot locate driver' then 'arrived' else 'searching' end);
  perform public.customer_cancel_ride(c,r,reason);
  assert (select cancellation_reason=reason and status='cancelled' from rides where id=r);
 end loop;
 foreach reason in array array['Vehicle issue','Safety concern','Emergency','Customer no-show','Cannot reach pickup','Customer requested cancellation'] loop
  r:=gen_random_uuid();
  insert into rides(id,customer_id,driver_id,status) values(r,c,d,case when reason='Customer no-show' then 'arrived' else 'accepted' end);
  begin
   perform public.close_ride_account(d);
   raise exception 'closure failed to block active ride';
  exception when others then if sqlerrm<>'ACTIVE_RIDE_EXISTS' then raise;end if; end;
  perform public.cancel_driver_with_reason(r,d,reason);
  assert (select cancellation_reason=reason from rides where id=r);
 end loop;
 perform public.close_ride_account(d);
 assert (select account_status='deleted' from public.profiles where id=d);
 assert (select cardinality(paths_row.paths)=2 from dispatch_private.account_cleanup paths_row where user_id=d);
end $$;
