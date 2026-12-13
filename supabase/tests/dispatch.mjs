// Run in an isolated PGlite database. Pass the three migration paths in chronological order.
// Uses @electric-sql/pglite 0.6.3 and @electric-sql/pglite-postgis 0.3.3.
// Scheduler, network, auth identity and final fare settlement are stubs.
import {pgcrypto} from '@electric-sql/pglite/contrib/pgcrypto'
import {PGlite} from '@electric-sql/pglite'
import {postgis} from '@electric-sql/pglite-postgis'
import {readFileSync} from 'node:fs'
const db=new PGlite({extensions:{postgis,pgcrypto}})
try{
await db.exec(`
create schema extensions;
create extension postgis schema extensions;
create role authenticated; create role anon; create role service_role;
create schema auth; create function auth.uid() returns uuid language sql as 'select null::uuid';
create schema dispatch_private; create function dispatch_private.enqueue() returns void language sql as 'select';
create schema cron; create function cron.schedule(text,text,text) returns void language sql as 'select';
create publication supabase_realtime;
create table ride_support_tickets(id uuid); create table ride_support_messages(id uuid);
create table user_roles(user_id uuid,role text);
create table auth.users(id uuid,email text);create table profiles(id uuid,phone_e164 text,account_status text);create table device_push_tokens(id uuid,token text,user_id uuid,app_role text);
create table vehicle_categories(id bigint,is_active boolean); create table service_area_pincode_vehicles(pincode_id bigint,vehicle_category_id bigint,is_enabled boolean);insert into vehicle_categories values(1,true);insert into service_area_pincode_vehicles values(1,1,true); create table service_areas(id bigint,is_active boolean);
create table service_area_pincodes(pincode text,id bigint,service_area_id bigint,is_active boolean);
create table service_area_commercial_configs(id bigint,pincode_id bigint,business_model text,is_active boolean,valid_from timestamptz,valid_until timestamptz);
create table service_area_dispatch_configs(pincode_id bigint,offer_batch_size int,max_radius_m integer,location_max_age_seconds int);
create table rides(id uuid primary key,status text,driver_id uuid,created_at timestamptz,vehicle_category_id bigint,pincode_id bigint,shared_auto_trip_id uuid,accepted_at timestamptz,commercial_model_snapshot text default 'commission',commercial_config_id bigint,pickup_location extensions.geography default 'POINT(77 28)');
create table shared_auto_trips(id uuid,lead_ride_id uuid);
create table ride_offers(id uuid default gen_random_uuid(),ride_id uuid,driver_id uuid,status text,offered_at timestamptz,expires_at timestamptz,responded_at timestamptz,unique(ride_id,driver_id));
create table ride_chain_offers(id uuid,next_ride_id uuid,driver_id uuid,status text,expires_at timestamptz);
create table ride_dispatch_attempts(ride_id uuid,attempted_at timestamptz default now(),search_radius_m int,offered_driver_count int,result text);
create table ride_events(ride_id uuid,actor_user_id uuid,event_type text,previous_status text,new_status text,details jsonb);
create table driver_profiles(user_id uuid,availability_status text,verification_status text,vehicle_category_id bigint,active_pincode_id bigint);
create table driver_locations(driver_id uuid,location extensions.geography,recorded_at timestamptz,geohash_7 text,accuracy_m numeric);
create table driver_service_pincodes(driver_id uuid,pincode_id bigint,status text);
create table driver_subscriptions(driver_id uuid,pincode_id bigint,status text,period_start timestamptz,period_end timestamptz);
create function get_ride_dispatch_context(uuid) returns jsonb language sql as $$select '{"pickup_ewkt":"SRID=4326;POINT(77 28)","dispatch":{}}'::jsonb$$;
`)
await db.exec(readFileSync(process.argv[2],'utf8'))
await db.exec(`
insert into service_areas values(1,true);
insert into service_area_pincodes values('123456',1,1,true,null);
insert into service_area_commercial_configs values(1,1,'commission',true,now(),null);
do $$
declare
 r uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); e uuid:=gen_random_uuid(); o uuid;
begin
 insert into rides values(r,'requested',null,now()-interval '30 seconds',1,1);
 perform advance_ride_search(r);
 assert (select count(*)=0 from ride_offers);
 insert into driver_profiles values(d,'offline','approved',1,null);
 insert into driver_locations values(d,'POINT(77 28)',now(),'x',5);
 insert into driver_service_pincodes values(d,1,'active');
 perform create_ride_offer_batch(r,2000);
 assert (select expires_at=now()+interval '270 seconds' from ride_offers);
 insert into driver_profiles values(e,'online','approved',1,1);
 insert into driver_locations values(e,'POINT(77 28)',now(),'x',5);
 insert into driver_service_pincodes values(e,1,'active');
 perform create_ride_offer_batch(r,2000);
 perform create_ride_offer_batch(r,2000);
 assert (select count(*)=2 from claim_offer_pushes(r,false));
 assert (select count(*)=0 from claim_offer_pushes(r,false));
 select id into o from ride_offers where driver_id=d;
 perform accept_ride_offer(o,d);
 assert (select status='withdrawn' from ride_offers where driver_id=e);
 assert (select driver_id=d from rides where id=r);
 update driver_profiles set last_manual_activity=now()-interval '61 minutes';
 r:=gen_random_uuid();
 insert into rides values(r,'searching',null,now()-interval '301 seconds',1,1);
 perform dispatch_private.tick();
 assert (select status='no_driver_found' from rides where id=r);
 assert (select availability_status='offline' from driver_profiles where user_id=e);
 assert (select availability_status='busy' from driver_profiles where user_id=d);
end;
$$;`)
await db.exec(`
create extension pgcrypto schema extensions;
alter table service_area_pincodes add column boundary extensions.geography;
alter table vehicle_categories add column name text,add column code text;
alter table service_area_commercial_configs add column subscription_amount numeric,add column subscription_period text,add column commission_percent numeric,add column currency text;
create table fare_configs(id bigint,service_area_id bigint,pincode_id bigint,vehicle_category_id bigint,is_active boolean,valid_from timestamptz,valid_until timestamptz,currency text,base_fare numeric,per_km_rate numeric,per_minute_rate numeric,minimum_fare numeric,booking_fee numeric,multiplier numeric);
insert into fare_configs values(7,1,1,1,true,now(),null,'INR',20,3,1,10,0,1),(9,1,2,1,true,now()+interval '1 day',null,'INR',70,5,8,10,0,1);
alter table rides alter id set default gen_random_uuid(),alter created_at set default now(),
add column customer_id uuid,add column service_area_id bigint,add column destination_location extensions.geography,
add column pickup_address text,add column destination_address text,add column estimated_distance_m int,add column estimated_duration_s int,
add column estimated_fare numeric,add column currency text,add column commercial_terms_snapshot jsonb,add column fare_config_id bigint,
add column fare_breakdown jsonb,add column booking_idempotency_key text,add column pickup_otp_hash text,add column fare_config_snapshot jsonb;
create table ride_pickup_pin_secrets(ride_id uuid primary key,customer_id uuid,pickup_pin text);
create function public.finish_ride_from_track(uuid,uuid) returns jsonb language sql as $$
 update public.rides set status='completed' where id=$1 and driver_id=$2 returning '{}'::jsonb; $$;
`)
for(const path of process.argv.slice(3,5)) await db.exec(readFileSync(path,'utf8'))
await db.exec(`
do $$
declare
 c uuid:=gen_random_uuid();d uuid:=gen_random_uuid();rid uuid; result jsonb; pin text;
begin
 insert into auth.users values(c,'test@example.invalid');
 insert into public.profiles values(c,'+919999999999','active');
 insert into public.user_roles values(c,'customer');
 assert (select user_id=c from resolve_push_recipients(array['test@example.invalid'],'customer','any','{}'));
 assert (select user_id=c from resolve_push_recipients(array['+919999999999'],'customer','any','{}'));
 assert (select user_id=c from resolve_push_recipients(array[c::text],'customer','any','{}'));
 assert get_ride_quote_context('123456',1,77,28)->'fare_config'->>'id'='7';
 assert parcel_price(1,1) is null;
 update public.service_area_pincode_vehicles set parcel_enabled=true,parcel_fare=80;
 assert parcel_price(1,1) is null;
 update public.parcel_settings set enabled=true;
 assert parcel_price(1,1)=80;
 result:=book_with_pin(c,'123456',1,77,28,77.1,28.1,'start','end',1000,120,80,'{"ride_mode":"parcel","parcel_description":"small box"}','unique-id-1','0123');
 assert result->>'pickup_pin'='0123';
 rid:=(result->'ride'->>'id')::uuid;
 assert (select fare_config_id=7 and (fare_config_snapshot->>'base_fare')::numeric=80 from rides where id=rid);
 result:=book_with_pin(c,'123456',1,77,28,77.1,28.1,'start','end',1000,120,80,'{}','unique-id-1','1234');
 assert result->>'pickup_pin'='0123' and result->>'created'='false';
 update rides set status='in_progress',driver_id=d where id=rid;
 select code into pin from dispatch_private.delivery where ride_id=rid;
 assert length(pin)=6;
 assert finish_delivery(rid,d,'invalid')->>'error'='invalid';
 assert (select status='in_progress' from rides where id=rid);
 perform finish_delivery(rid,d,pin);
 assert (select status='completed' from rides where id=rid);
 update public.service_area_pincodes set is_active=false,archived_at=now();
 assert parcel_price(1,1) is null;
 assert (select status='completed' from rides where id=rid);
end $$;
`)

// Optionally include the refinement migration as the fourth argument.
if(process.argv[5]){
await db.exec(`
alter table auth.users add primary key(id);
alter table profiles add column full_name text, add column avatar_url text;
alter table ride_events add column created_at timestamptz default now();
alter table ride_support_tickets add column submitted_by uuid,add column subject text,
 add column status text, add column updated_at timestamptz, add column app_role text;
create or replace function auth.uid() returns uuid language sql as 'select current_setting(''test.uid'')::uuid';
insert into auth.users values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','test@example.org');
insert into profiles(id,phone_e164,account_status) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','+911111111111','active');
insert into user_roles values('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','driver');
`)
await db.exec(readFileSync(process.argv[5],'utf8'))
await db.exec(`
insert into driver_announcements values(gen_random_uuid(),'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','News','Example',now());
set role service_role;
do $$begin
 assert (select count(*) from resolve_push_recipients(array['test@example.org'],'driver','any','{}'))=1;
 assert (select count(*) from resolve_push_recipients(array['+911111111111'],'customer','any','{}'))=0;
 assert (select count(*) from resolve_push_recipients(null,'driver','any','{}'))>=1;
end$$;
reset role;
set role authenticated;
set test.uid='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
do $$begin
 assert not has_function_privilege('authenticated','resolve_push_recipients(text[],text,text,text[])','execute');
 assert (select count(*) from driver_notification_history() where kind='announcement')=1;
 assert (select phone_e164 from my_driver_profile())='+911111111111';
end$$;
set test.uid='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
do $$begin
 assert (select count(*) from driver_notification_history())=0;
 assert (select count(*) from my_driver_profile())=0;
end$$;
`)
}
if(process.argv[6]) await (await import('./progressive.mjs')).progressive(db,process.argv.slice(6))
console.log('PASS');await db.close()
}catch(e){console.log(e.message,e.where,e.position);process.exit(1)}
