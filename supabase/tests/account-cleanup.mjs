import assert from 'node:assert/strict'
import {PGlite} from '@electric-sql/pglite'
import {readFileSync} from 'node:fs'
const db=new PGlite()
const owner=crypto.randomUUID(), admin=crypto.randomUUID()
const run=async sql=>(await db.query(sql)).rows[0]
try{
await db.exec(`
create schema cron;create function cron.schedule(text,text,text) returns void language sql as 'select';create schema auth; create schema storage; create schema ride_intelligence; create schema dispatch_private;
create role authenticated;create role anon;create role service_role;
create function auth.uid() returns uuid language sql as 'select $$${owner}$$::uuid';
create table auth.users(id uuid,deleted_at timestamptz);
create table storage.objects(bucket_id text,name text);
create table profiles(id uuid,account_status text,phone_e164 text,avatar_url text,full_name text);
create table user_roles(user_id uuid,role text);
create table driver_profiles(user_id uuid,availability_status text,verification_status text,active_pincode_id int,vehicle_registration text,vehicle_make text,vehicle_color text,vehicle_model text);
create table rides(driver_id uuid,customer_id uuid,status text);
create table shared_auto_trips(driver_id uuid,status text);
create table ride_chain_offers(driver_id uuid,status text,expires_at timestamptz);
create table ride_offers(driver_id uuid,status text,responded_at timestamptz);
create table driver_locations(driver_id uuid);create table driver_service_pincodes(driver_id uuid);
create table driver_documents(driver_id uuid);create table driver_change_requests(driver_id uuid);
create table device_push_tokens(user_id uuid);
create table ride_share_links(created_by uuid,revoked_at timestamptz);
create table ride_support_tickets(id uuid,submitted_by uuid,attachment_path text,subject text,description text,category text,priority text,assigned_to uuid,admin_responded_at timestamptz,status text);
create table ride_support_messages(ticket_id uuid);
create table ride_intelligence.triage(ticket uuid,disposition text);
create table ride_intelligence.dialogs(owner_id uuid,priority int);
create table ride_intelligence.memory(owner_id uuid);
create table ride_intelligence.place_limits(actor uuid);
create table dispatch_private.account_cleanup(user_id uuid primary key,paths text[],created_at timestamptz);
create table dispatch_private.cleanup_key(secret uuid);
insert into dispatch_private.cleanup_key values('${admin}');
insert into profiles values('${owner}','active'),('${admin}','active');
insert into auth.users values('${owner}');
insert into user_roles values('${admin}','admin');
insert into driver_profiles values('${owner}');
insert into ride_intelligence.memory values('${owner}'),('${admin}');
insert into ride_intelligence.dialogs values('${owner}',0);
insert into rides values(null,'${owner}','in_progress');
insert into storage.objects values('ride-support','${owner}/x'),('driver-documents','${owner}/y'),('ride-support','${admin}/z');
`)
await db.exec(readFileSync('supabase/migrations/20261231100000_account_privacy.sql','utf8'))
await db.exec(`
create table driver_subscriptions(id uuid);create table ledger_entries(id uuid);
create table payment_records(id uuid);create table ride_location_points(id uuid);
create table shared_auto_trip_bookings(id uuid);create table shared_auto_trip_stops(id uuid);
create function public.my_driver_profile() returns uuid language sql security definer set search_path='' as $$select auth.uid()$$;
create function public.reply_to_support_ticket() returns void language plpgsql security definer set search_path='' as $$
begin if auth.uid() is null then raise exception 'Denied';end if;end$$;
`)
await db.exec(readFileSync('supabase/migrations/20261231102000_recovery_session_scope.sql','utf8'))
assert.equal((await run('select my_driver_profile() id')).id,owner)
const close=(id,action='request')=>run(`select account_window('${id}','${action}') job`)
await assert.rejects(close(admin),/eligible/)
await assert.rejects(close(owner),/ACTIVE_RIDE/)
await db.exec("update rides set status='completed'")
await assert.rejects(run(`select close_unused_driver('${owner}','${admin}')`),/eligible/)
const {job}=await close(owner)
assert.equal(job.state,'pending')
assert.equal((await run('select my_driver_profile() id')).id,null)
await assert.rejects(run('select reply_to_support_ticket()'),/Denied/)
assert.equal((await close(owner)).job.due_at,job.due_at)
assert((await run("select due_at-requested_at=interval '48 hours' ok from dispatch_private.account_deletions")).ok)
await assert.rejects(run(`select close_ride_account('${owner}')`),/Recovery period/)
await db.exec("select dispatch_private.finalize_accounts()")
assert.equal((await close(owner,'restore')).job.state,'restored')
assert.equal((await run("select dispatch_private.session_not_deleted() ok")).ok,true)
await close(owner)
await db.exec("update dispatch_private.account_deletions set due_at=now()")
assert.equal((await close(owner,'restore')).job.state,'expired')
await db.exec("select dispatch_private.finalize_accounts()")
assert.equal((await close(owner,'status')).job.state,'deleted')
assert.equal((await run("select owner_id from ride_intelligence.memory")).owner_id,admin)
assert.equal(await run('select * from ride_intelligence.dialogs'),undefined)
assert.equal((await run('select dispatch_private.session_not_deleted() ok')).ok,false)
const finish=()=>run(`select account_cleanup_job('${owner}',true)`)
await assert.rejects(finish(),/incomplete/)
await db.exec("update dispatch_private.account_cleanup set created_at=now()-interval '10 minutes'")
const retry=await run(`select account_cleanup_job(null,false,'${admin}') job`)
assert.deepEqual(retry.job.support,[owner+'/x'])
await db.exec(`delete from storage.objects where name like '${owner}/%';update auth.users set deleted_at=now()`)
await finish()
assert.equal(await run('select * from dispatch_private.account_cleanup'),undefined)
console.log('PASS account deletion eligibility, isolation, storage retries, session block and retained rides')
} catch(e){ console.error(e.message,e.where,e.position);process.exitCode=1 }finally{await db.close()}
