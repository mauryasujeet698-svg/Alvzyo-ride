create table dispatch_private.account_deletions(
 user_id uuid primary key, prior_status text not null, requested_at timestamptz not null default now(),
 due_at timestamptz not null default now()+interval '48 hours', retry_at timestamptz, attempts int not null default 0);
create index account_expiry on dispatch_private.account_deletions(due_at);
revoke all on dispatch_private.account_deletions from public,anon,authenticated;
-- Deny access during the remaining lifetime of an already issued JWT.
create function dispatch_private.session_not_deleted() returns boolean stable language sql security definer set search_path='' as $$
 select not exists(select from public.profiles where id=auth.uid() and account_status='deleted') and not exists(select from dispatch_private.account_deletions where user_id=auth.uid())
$$;
revoke all on function dispatch_private.session_not_deleted from public,anon;
grant execute on function dispatch_private.session_not_deleted to authenticated;
do $$
declare rel regclass;
begin
 foreach rel in array array['public.profiles'::regclass,'public.driver_profiles'::regclass,
  'public.user_roles'::regclass,'public.ride_support_messages'::regclass,'public.ride_support_tickets'::regclass,
  'public.driver_documents'::regclass,'public.rides'::regclass,'public.device_push_tokens'::regclass,
  'storage.objects'::regclass] loop
  execute format('create policy account_not_deleted on %s as restrictive for all to authenticated using ((select dispatch_private.session_not_deleted())) with check ((select dispatch_private.session_not_deleted()))',rel);
 end loop;
end $$;
alter table dispatch_private.account_cleanup add column support_files text[] not null default '{}';
create or replace function public.close_ride_account(p_user uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare paths text[]; support_paths text[];
begin
 if not exists(select from dispatch_private.account_deletions where user_id=p_user and due_at<=now()) then raise exception 'Recovery period not elapsed'; end if;
 perform 1 from public.profiles where id=p_user for update;
 if not found or exists(select 1 from public.user_roles where user_id=p_user and role::text='admin') then raise exception 'Account not eligible';end if;
 perform 1 from public.driver_profiles where user_id=p_user for update;
 if exists(select 1 from public.rides where (customer_id=p_user or driver_id=p_user)
 and status in ('requested','searching','offered','accepted','driver_arriving','arrived','in_progress'))
 or exists(select 1 from public.shared_auto_trips where driver_id=p_user and status in ('matching','assigned','in_progress'))
 or exists(select 1 from public.ride_chain_offers where driver_id=p_user and status='preaccepted' and expires_at>now())
 then raise exception 'ACTIVE_RIDE_EXISTS';end if;
 select coalesce(array_agg(name),'{}') into paths from storage.objects where bucket_id='driver-documents' and name like p_user::text||'/%';
 select coalesce(array_agg(name),'{}') into support_paths from storage.objects
  where bucket_id='ride-support' and name like p_user::text||'/%';
 insert into dispatch_private.account_cleanup(user_id,paths,support_files,created_at) values(p_user,paths,support_paths,now())
 on conflict(user_id) do update set paths=excluded.paths,support_files=excluded.support_files;
 delete from ride_intelligence.memory where owner_id=p_user;
 delete from ride_intelligence.dialogs where owner_id=p_user;
 delete from ride_intelligence.place_limits where actor=p_user;
 delete from public.driver_service_pincodes where driver_id=p_user;
 update public.ride_share_links set revoked_at=now() where created_by=p_user and revoked_at is null;
 -- Keep safety and dispute records. Scrub ordinary automated conversations.
 update public.ride_support_tickets set attachment_path=null where submitted_by=p_user and attachment_path is not null;
 with scrubbed as (
   update public.ride_support_tickets t set subject='Deleted account',description='Removed by owner'
   where submitted_by=p_user and category not in ('payment','safety') and priority in ('normal','low')
     and assigned_to is null and admin_responded_at is null and status in ('resolved','closed')
     and exists(select from ride_intelligence.triage tr where tr.ticket=t.id and tr.disposition='resolved')
   returning id
 ) delete from public.ride_support_messages where ticket_id in(select id from scrubbed);
 update public.ride_offers set status='withdrawn',responded_at=now() where driver_id=p_user and status='pending';
 update public.driver_profiles set availability_status='offline',verification_status='suspended',active_pincode_id=null,
  vehicle_registration=null,vehicle_make=null,vehicle_color=null,vehicle_model=null where user_id=p_user;
 delete from public.driver_locations where driver_id=p_user;
 delete from public.driver_documents where driver_id=p_user;
 delete from public.driver_change_requests where driver_id=p_user;
 delete from public.device_push_tokens where user_id=p_user;
 update public.profiles set account_status='deleted',phone_e164=null,avatar_url=null,full_name=null where id=p_user;
 return jsonb_build_object('paths',paths,'support',support_paths);
end $$;
revoke all on function public.close_ride_account from public,anon,authenticated;
revoke execute on function public.close_ride_account from service_role;

revoke all on dispatch_private.cleanup_key from public,anon,authenticated;
create or replace function public.account_cleanup_job(p_user uuid,done boolean,proof text default null) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 if done then
   if not exists(select from public.profiles where id=p_user and account_status='deleted')
    or exists(select from auth.users where id=p_user and deleted_at is null)
    or exists(select from storage.objects where bucket_id in ('driver-documents','ride-support') and name like p_user::text||'/%')
   then raise exception 'Cleanup incomplete'; end if;
   delete from dispatch_private.account_cleanup where user_id=p_user; return '{}';end if;
 if not exists(select 1 from dispatch_private.cleanup_key where secret::text=proof) then raise exception 'Invalid worker';end if;
 update dispatch_private.account_cleanup set created_at=now() where user_id=(
 select user_id from dispatch_private.account_cleanup where created_at<now()-interval '1 minute' order by created_at limit 1 for update skip locked) returning user_id into p_user;
 return (select jsonb_build_object('uid',user_id,'paths',array(select name from storage.objects where bucket_id='driver-documents' and name like dispatch_private.account_cleanup.user_id::text||'/%'),
   'support',array(select name from storage.objects where bucket_id='ride-support' and name like dispatch_private.account_cleanup.user_id::text||'/%')) from dispatch_private.account_cleanup
 where user_id=p_user);
end $$;
revoke all on function public.account_cleanup_job from public,anon,authenticated;
grant execute on function public.account_cleanup_job to service_role;

-- No role can approve or extend the recovery window. The client supplies no dates.
create or replace function dispatch_private.protect_closure() returns trigger language plpgsql set search_path='' security definer as $$
begin
 if (old.account_status='deleted' and new.account_status<>'deleted') or
 (new.account_status='active' and exists(select from dispatch_private.account_deletions where user_id=old.id))
 then raise exception 'Account unavailable';end if;
 return new;
end $$;
revoke all on function dispatch_private.protect_closure from public,anon,authenticated;
create trigger protect_closure before update of account_status on public.profiles for each row execute function dispatch_private.protect_closure();

create function public.account_window(p_user uuid, p_action text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p text; d dispatch_private.account_deletions%rowtype;
begin
 select account_status into p from public.profiles where id=p_user for update;
 if not found or p='deleted' then return '{"state":"deleted"}';end if;
 select * into d from dispatch_private.account_deletions where user_id=p_user for update;
 if d.user_id is not null then
   if d.due_at<=clock_timestamp() then return '{"state":"expired"}'; end if;
   if p_action='restore' then
     delete from dispatch_private.account_deletions where user_id=p_user;
     update public.profiles set account_status=d.prior_status where id=p_user and account_status='restricted';
     return '{"state":"restored"}';
   end if;
   return jsonb_build_object('state','pending','due_at',d.due_at);
 end if;
 if p_action='status' then return '{"state":"none"}';end if;
 if p_action is distinct from 'request' or exists(select from public.user_roles where user_id=p_user and role='admin') then raise exception 'Account not eligible';end if;
 perform 1 from public.driver_profiles where user_id=p_user for update;
 if exists(select from public.rides where (customer_id=p_user or driver_id=p_user)
 and status in ('requested','searching','offered','accepted','driver_arriving','arrived','in_progress'))
 or exists(select from public.shared_auto_trips where driver_id=p_user and status in ('matching','assigned','in_progress'))
 or exists(select from public.ride_chain_offers where driver_id=p_user and status='preaccepted' and expires_at>now())
 then raise exception 'ACTIVE_RIDE_EXISTS';end if;
 insert into dispatch_private.account_deletions(user_id,prior_status) values(p_user,p) returning * into d;
 update public.profiles set account_status='restricted' where id=p_user and account_status='active';
 update public.driver_profiles set availability_status='offline' where user_id=p_user;
 update public.ride_offers set status='withdrawn',responded_at=now() where driver_id=p_user and status='pending';
 update public.ride_share_links set revoked_at=now() where created_by=p_user and revoked_at is null;
 delete from public.device_push_tokens where user_id=p_user;
 return jsonb_build_object('state','pending','due_at',d.due_at);
end $$;
revoke all on function public.account_window from public,anon,authenticated;
grant execute on function public.account_window to service_role;

create function dispatch_private.finalize_accounts() returns void
language plpgsql security definer set search_path='' as $$
declare v uuid;
begin
 if not pg_try_advisory_xact_lock(80464421) then return;end if;
 for v in select user_id from dispatch_private.account_deletions where due_at<=now()
 and (retry_at is null or retry_at<=now()) order by due_at limit 50 loop
  begin
   perform 1 from public.profiles where id=v for update;
   perform 1 from dispatch_private.account_deletions where user_id=v and due_at<=now() for update;
   if found then
    perform public.close_ride_account(v);
    delete from dispatch_private.account_deletions where user_id=v;
   end if;
  exception when others then
   update dispatch_private.account_deletions set attempts=attempts+1,retry_at=now()+interval '5 minutes' where user_id=v;
  end;
 end loop;
end $$;
revoke all on function dispatch_private.finalize_accounts from public,anon,authenticated;
select cron.schedule('alvzyo-account-expiry','* * * * *','select dispatch_private.finalize_accounts()');
-- Use the same tracked worker for eligible admin deletions. No admin-selected storage paths.
create function public.close_unused_driver(p_user uuid,p_admin uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 if not exists(select from public.profiles p join public.user_roles u on u.user_id=p.id
   where p.id=p_admin and p.account_status='active' and u.role='admin')
 then raise exception 'Administrator required';end if;
 perform 1 from public.profiles where id=p_user and account_status<>'deleted' for update;
 if not found or not exists(select from public.driver_profiles where user_id=p_user)
   or exists(select from public.rides where driver_id=p_user or customer_id=p_user)
   or exists(select from public.ride_support_tickets where submitted_by=p_user)
   or exists(select from ride_intelligence.dialogs where owner_id=p_user and priority>0)
 then raise exception 'Account not eligible';end if;
 perform public.account_window(p_user,'request');
end $$;
revoke all on function public.close_unused_driver from public,anon,authenticated;
grant execute on function public.close_unused_driver to service_role;
