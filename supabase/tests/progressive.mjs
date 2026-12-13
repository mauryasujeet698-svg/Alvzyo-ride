// Reuse the accepted PostGIS fixtures. All clocks and drivers here are synthetic.
import {readFileSync} from 'node:fs'
export async function progressive(db,paths){
await db.exec(`
reset role;
alter table rides add column ride_mode text default 'private', add column passenger_count int default 1,
 add column started_at timestamptz, add column actual_distance_m int, add column actual_duration_s int,
 add column final_fare numeric, add column final_fare_breakdown jsonb;
alter table driver_profiles add column vehicle_registration text, add column vehicle_make text, add column vehicle_model text, add column vehicle_color text, add primary key(user_id);
alter table driver_locations add column heading_degrees numeric, add column speed_mps numeric, add column updated_at timestamptz,add primary key(driver_id);
alter table ride_chain_offers add column current_ride_id uuid,add column responded_at timestamptz;
create table ride_location_points(ride_id uuid,driver_id uuid,location extensions.geography, accuracy_m numeric, recorded_at timestamptz,heading_degrees numeric,speed_mps numeric);
create function finish_ride(uuid,uuid,numeric) returns jsonb language sql as $$update public.rides set status='completed',final_fare=$3 where id=$1 returning '{}'::jsonb$$;
update service_area_pincodes set is_active=true,archived_at=null;
`)
for (const path of paths) await db.exec(readFileSync(path,'utf8'))
await db.exec(`
create temp table timing(ms numeric);
do $$
declare r uuid:=gen_random_uuid(); d uuid; first_d uuid; first_o uuid; started timestamptz; n int; x int;
 rad int[]:=array[1000,2000,4000,6000,8000,10000,12000,15000];
begin
 for n in 1..8 loop
  assert search_radius((n-1)*5,30001,false)=rad[n];
  assert search_radius((n-1)*5,30000,false)=least(rad[n],10000);
  assert search_radius((n-1)*5,70000,true)=least(rad[n],10000);
  if n>1 then assert search_radius((n-1)*5-0.1,30001,false)=rad[n-1]; end if;
 end loop;
 update driver_profiles set verification_status='pending';
 insert into rides(id,status,created_at,vehicle_category_id,pincode_id,estimated_distance_m) values(r,'requested',now(),1,1,30000);
 for n in 1..8 loop
   d:=gen_random_uuid();
   if n=1 then first_d:=d; end if;
   insert into driver_profiles(user_id,availability_status,verification_status,vehicle_category_id,active_pincode_id)
     values(d,case when n=1 then 'offline' else 'online' end,'approved',1,1);
   insert into driver_locations(driver_id,recorded_at,accuracy_m,location)
     values(d,now(),5,extensions.st_project('POINT(77 28)'::extensions.geography,rad[n]-300,0));
 end loop;
 for n in 1..6 loop
   update rides set created_at=now()-make_interval(secs=>(n-1)*5) where id=r;
   started:=clock_timestamp();
   perform advance_ride_search(r);
   if n=1 then insert into timing values(extract(epoch from clock_timestamp()-started)*1000); end if;
   select count(*) into x from ride_offers where ride_id=r and status='pending';
   assert x=n,format('stage %s got %s',n,x);
 end loop;
 update rides set created_at=now()-interval '36 seconds' where id=r;
 perform advance_ride_search(r);
 assert (select count(*) from ride_offers where ride_id=r)=6;
 update rides set estimated_distance_m=30001 where id=r;
 perform dispatch_private.stage_tick();
 assert (select count(*) from ride_offers where ride_id=r)=8;
 select id into first_o from ride_offers where ride_id=r and driver_id=first_d;
 assert (select availability_status='offline' from driver_profiles where user_id=first_d);
 perform accept_ride_offer(first_o,first_d);
 assert (select count(*) from ride_offers where ride_id=r and status='withdrawn')=7;
 assert (select driver_id=first_d from rides where id=r);
end $$;
set test.uid='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
do $$
declare d uuid:=auth.uid(); r uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); req uuid; result jsonb;
begin
 insert into driver_profiles(user_id,verification_status,availability_status,vehicle_color,vehicle_category_id)
 values(d,'approved','offline','Blue',1);
 insert into profiles(id,account_status) values(a,'active');
 insert into user_roles values(a,'admin');
 req:=request_driver_change('{"vehicle_color":"Red"}');
 assert (select vehicle_color='Blue' from driver_profiles where user_id=d);
 perform review_driver_change(a,req,'rejected');
 assert (select vehicle_color='Blue' from driver_profiles where user_id=d);
 req:=request_driver_change('{"vehicle_color":"Red"}');
 perform review_driver_change(a,req,'approved');
 assert (select vehicle_color='Red' from driver_profiles where user_id=d);
 perform set_driver_availability(d,'123456',true);
 assert (select availability_status='online' from driver_profiles where user_id=d);
 insert into rides(id,status,customer_id,driver_id,started_at,estimated_fare,destination_location,fare_config_snapshot,estimated_distance_m)
 values(r,'in_progress',d,d,now()-interval '100 seconds',150,'POINT(77.1 28)','{"base_fare":20,"per_km_rate":10,"minimum_fare":25}',10000);
 insert into ride_location_points(ride_id,driver_id,location,accuracy_m,recorded_at)
 values(r,d,'POINT(77.002 28)',5,now()-interval '50 seconds');
 perform record_driver_ride_location(d,77.01,28,5,1,0);
 begin
   perform finish_ride_from_track(r,d);
   raise exception 'Missing approval guard';
 exception when others then if sqlerrm not like 'Customer must confirm%' then raise;end if;end;
 perform authorize_early_stop(r,'stop_here');
 update ride_location_points set location='POINT(78 28)' where ride_id=r and recorded_at<now();
 begin
   perform finish_ride_from_track(r,d);
   raise exception 'Missed GPS anomaly';
 exception when others then if sqlerrm not like 'Insufficient reliable%' then raise;end if;end;
 update ride_location_points set location='POINT(77.002 28)' where ride_id=r and recorded_at<now();
 result:=finish_ride_from_track(r,d);
 assert result->>'fare_calculation_source'='early_gps_track';
 assert (select final_fare between 29 and 31 from rides where id=r);
 assert finish_ride_from_track(r,d)->>'duplicate'='true';
 r:=gen_random_uuid();
 insert into rides(id,status,customer_id,driver_id,started_at,estimated_fare,destination_location,fare_config_snapshot,estimated_distance_m)
 values(r,'in_progress',d,d,now()-interval '100 seconds',50,'POINT(77.01 28)','{"base_fare":20,"per_km_rate":10}',1000);
 insert into ride_location_points(ride_id,driver_id,location,accuracy_m,recorded_at)
 values(r,d,'POINT(77.002 28)',5,now()-interval '50 seconds'),(r,d,'POINT(77.01 28)',5,now());
 assert finish_ride_from_track(r,d)->>'fare_calculation_source'='gps_track';
 assert not has_function_privilege('authenticated','public.review_driver_change(uuid,uuid,text)','execute');
 assert not has_function_privilege('authenticated','public.offer_pickup(uuid,uuid)','execute');
end $$;
`)
console.log('First stage SQL time in isolated PostGIS fixture (ms)',(await db.query('select ms from timing')).rows[0].ms)
console.log('Timed stages, eligibility, acceptance, review and early billing passed')
}
