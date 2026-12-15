-- No ride triggers or client grants. Only the authenticated Edge gateway calls this API.
create schema ride_intelligence;
revoke all on schema ride_intelligence from public,anon,authenticated;
create table ride_intelligence.settings(
 singleton boolean primary key default true check(singleton),
 flags jsonb not null default '{"master":false,"customer":false,"driver":false,"monitor":false,"alerts":false,"assistant":false,"fare":false,"pincode":false,"service":false,"notification":false}',
 job_token uuid not null default gen_random_uuid()
);
insert into ride_intelligence.settings default values;
create table ride_intelligence.audit(
 id uuid primary key default gen_random_uuid(), actor uuid not null, created_at timestamptz default now(),
 request text, tool text not null, params jsonb not null default '{}', state text not null,
 confirmation_required boolean default false, confirmed_by uuid, confirmed_at timestamptz,result jsonb
);
create index ai_requests_by_actor on ride_intelligence.audit(actor,created_at desc);
create index ai_recent on ride_intelligence.audit(created_at desc);
create table ride_intelligence.reports(
 bucket timestamptz primary key, metrics jsonb not null, insight text, severity text,alert_key text);
create table ride_intelligence.triage(ticket uuid primary key, processed_at timestamptz default now(), disposition text not null);
create index if not exists ride_ai_window on public.rides(created_at desc);
create index if not exists support_ai_window on public.ride_support_tickets(created_at desc);
revoke all on all tables in schema ride_intelligence from public,anon,authenticated;
alter table ride_intelligence.audit enable row level security;
alter table ride_intelligence.settings enable row level security;
alter table ride_intelligence.reports enable row level security;
alter table ride_intelligence.triage enable row level security;

create function ride_intelligence.summary(since_at timestamptz) returns jsonb
language sql stable set search_path='' as $$
 with windowed as materialized (
 select r.status,r.pincode_id,r.accepted_at,r.created_at,r.started_at,r.final_fare,r.estimated_fare
 from public.rides r where r.created_at>=since_at
 ), grouped as (
 select p.pincode,count(*) total,count(*) filter(where status='no_driver_found') failed,
 count(*) filter(where status='cancelled') cancelled from windowed w
 join public.service_area_pincodes p on p.id=w.pincode_id group by p.pincode)
 select jsonb_build_object('requests',count(*),'matched',count(accepted_at),
 'completed',count(*) filter(where status='completed'),
 'failed',count(*) filter(where status='no_driver_found'),
 'cancelled',count(*) filter(where status='cancelled'),
 'cancelled_after_start',count(*) filter(where status='cancelled' and started_at is not null),
 'matching_over_2m',count(*) filter(where accepted_at-created_at>interval '2 min'),
 'pickup_over_15m',count(*) filter(where started_at-accepted_at>interval '15 min'),
 'above_quote_25pct',count(*) filter(where final_fare>estimated_fare*1.25),
 'failed_by_area',coalesce((select jsonb_agg(to_jsonb(g)) from (select * from grouped where failed>0 order by failed desc,pincode limit 10)g),'[]'),
 'cancelled_by_area',coalesce((select jsonb_agg(to_jsonb(g)) from (select * from grouped where cancelled>0 order by cancelled desc,pincode limit 10)g),'[]'),
 'support',coalesce((select jsonb_object_agg(category,n) from (select category,count(*) n from public.ride_support_tickets where created_at>=since_at group by category order by n desc limit 8) t),'{}'))
 from windowed;
$$;

create function public.ride_ai_gateway(actor_id uuid, op text, args jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 flags_now jsonb; job uuid; is_admin boolean; cap text; activity ride_intelligence.audit%rowtype;
 t public.ride_support_tickets%rowtype; target text; input jsonb; result_data jsonb; current_row jsonb;
 pin public.service_area_pincodes%rowtype; vehicle public.vehicle_categories%rowtype; fare public.fare_configs%rowtype;
 followup text; prior_answer text; area_id bigint; amount numeric; enabled boolean; stamp timestamptz:=date_trunc('hour',now());
begin
 select flags,job_token into flags_now,job from ride_intelligence.settings for update;
 if op in ('sample','report') then
   if args->>'token' is distinct from job::text or not (flags_now @> '{"master":true,"monitor":true}') then return '{}';end if;
   if op='sample' then
     insert into ride_intelligence.reports(bucket,metrics) values(stamp,ride_intelligence.summary(now()-interval '24 hours'))
       on conflict do nothing returning metrics into result_data;
     if not found then return '{}';end if;
     delete from ride_intelligence.reports where bucket<now()-interval '30 days';
     if result_data=(select metrics from ride_intelligence.reports where insight is not null and bucket<stamp order by bucket desc limit 1) then return '{}';end if;
     return result_data;
   end if;
   update ride_intelligence.reports set insight=left(args->>'insight',500),
     severity=case when flags_now->>'alerts'='true' and args->>'severity' in ('warning','critical') then args->>'severity' else 'info' end,
     alert_key=left(args->>'issue',40) where bucket=stamp and insight is null;
   return '{}';
 end if;
 if not exists(select 1 from public.profiles where id=actor_id and account_status='active') then raise exception 'Active account required';end if;
 select exists(select 1 from public.user_roles where user_id=actor_id and role='admin') into is_admin;
 if op in ('support','reply') then
   select * into t from public.ride_support_tickets where id=(args->>'ticket')::uuid and submitted_by=actor_id for update;
   if not found or t.status not in ('open','in_progress') or t.assigned_to is not null or t.admin_responded_at is not null or t.created_at<now()-interval '10 minutes'
     then return '{}';end if;
   if t.status='in_progress' then
     if args->>'message' is null or (select count(*) from public.ride_support_messages where ticket_id=t.id)<>2 then return '{}';end if;
     select body into followup from public.ride_support_messages where ticket_id=t.id and author_role='owner' and id=(args->>'message')::uuid;
     select body into prior_answer from public.ride_support_messages where ticket_id=t.id and author_role='admin' and body like '[AI] %';
     if followup is null or prior_answer is null then return '{}';end if;
   elsif exists(select 1 from public.ride_support_messages where ticket_id=t.id) then return '{}';end if;
   cap:=t.app_role;
   if not (flags_now->>'master'='true' and flags_now->>cap='true') then return '{}';end if;
   if op='reply' then
     update ride_intelligence.triage set disposition=case when args->>'resolved'='true' then 'resolved' else 'escalated' end
       where ticket=t.id and disposition='pending';
     if not found then return '{}';end if;
     update ride_intelligence.audit set state=case when args->>'resolved'='true' then 'resolved' else 'escalated' end where actor=actor_id and tool='support' and request=t.id::text and state='pending';
     insert into public.ride_support_messages(ticket_id,author_role,body) values(t.id,'admin','[AI] '||left(args->>'answer',900));
     update public.ride_support_tickets set status=case when args->>'resolved'='true' then 'resolved' else 'open' end,
       priority=case when args->>'urgent'='true' then 'urgent' else priority end,
       admin_unread=args->>'resolved'<>'true',updated_at=now() where id=t.id;
     return '{"saved":true}';
   end if;
 elsif not is_admin then raise exception 'Administrator required';
 elsif op='panel' then
   return jsonb_build_object('flags',flags_now,'areas',(select jsonb_agg(to_jsonb(s)) from (select id,name,city from public.service_areas where is_active order by id limit 30)s),
    'audit',(select jsonb_agg(to_jsonb(a)) from (select created_at,tool,state,params,confirmed_at from ride_intelligence.audit where tool<>'support' order by created_at desc limit 15)a),
    'report',(select to_jsonb(r) from ride_intelligence.reports r where insight is not null order by bucket desc limit 1),
    'alerts',case when flags_now @> '{"master":true,"monitor":true,"alerts":true}' then
      (select jsonb_agg(to_jsonb(a)) from (select distinct on(alert_key) bucket,severity,insight,alert_key from ride_intelligence.reports where bucket>now()-interval '24 hours' and severity in ('warning','critical') order by alert_key,bucket desc limit 6)a) end);
 elsif op='toggle' then
   if not(flags_now ? (args->>'key')) or jsonb_typeof(args->'value') is distinct from 'boolean' then raise exception 'Invalid control';end if;
   update ride_intelligence.settings set flags=flags||jsonb_build_object(args->>'key',args->'value');
   update ride_intelligence.audit set state='expired' where state='proposed';
   insert into ride_intelligence.audit(actor,tool,params,state)values(actor_id,'control',args,'success');
   return '{"saved":true}';
 elsif not(flags_now @> '{"master":true,"assistant":true}') then return '{"error":"AI Assistant is disabled"}';
 end if;
 if op in ('support','ask') then
   if (select count(*) from ride_intelligence.audit where actor=actor_id and created_at>now()-interval '1 hour')>=(case when op='support' then 6 else 30 end)
     or (select count(*) from ride_intelligence.audit where created_at>now()-interval '24 hours')>=500 then return '{"error":"AI limit reached"}';end if;
   if op='support' then
      if followup is null then
        insert into ride_intelligence.triage(ticket,disposition)values(t.id,'pending')on conflict do nothing;
      else
        update ride_intelligence.triage set disposition='pending',processed_at=now() where ticket=t.id and disposition='resolved';
      end if;
      if not found then return '{}';end if;
   end if;
   insert into ride_intelligence.audit(actor,tool,request,state) values(actor_id,op,case when op='ask' then left(args->>'request',600) else t.id::text end,'pending')returning * into activity;
   if op='ask' then return jsonb_build_object('id',activity.id);end if;
   return jsonb_build_object('id',activity.id,'category',t.category,'role',t.app_role,'question',left(coalesce(followup,t.subject||' '||t.description),1500),'previous',case when followup is not null then left(t.description,400)||' / '||prior_answer end,
    'length',length(coalesce(followup,t.description)),'attachment',t.attachment_path is not null,'ride',(select jsonb_build_object('status',status,'fare',final_fare,'currency',currency) from public.rides where id=t.ride_id and actor_id in (driver_id,customer_id)));
 end if;
 if op not in ('plan','confirm','failed','sent') then raise exception 'Unknown operation';end if;
 select * into activity from ride_intelligence.audit where id=(args->>'id')::uuid and actor=actor_id and created_at>now()-interval '5 minutes' for update;
 if not found then return '{"error":"Request expired"}';end if;
 if op in ('sent','failed') and activity.state in ('pending','sending') then
   update ride_intelligence.audit set result=jsonb_build_object('message',left(args->>'message',120)),state=case when op='sent' and state='sending' then 'success' else 'failed' end where id=activity.id;
   return '{}';
 end if;
 if op='plan' and activity.state='pending' then
   target:=args->>'tool'; input:=args->'params';
 elsif op='confirm' and activity.state='proposed' then
   target:=activity.tool;input:=activity.params;
 else return '{"error":"Request already handled"}';end if;
 cap:=case target when 'set_vehicle_fare' then 'fare' when 'add_service_pincode' then 'pincode' when 'enable_service' then 'service' when 'disable_service' then 'service' when 'notify_self' then 'notification' end;
 update ride_intelligence.audit set tool=coalesce(target,'invalid'),params=coalesce(input,'{}'),confirmation_required=cap is not null,
   confirmed_by=case when op='confirm' then actor_id end,confirmed_at=case when op='confirm' then now() end where id=activity.id;
 begin
   if cap is not null and flags_now->>cap is distinct from 'true' then raise exception 'Capability disabled';end if;
   if target in ('get_ride_summary','get_failed_searches','get_cancellations') then
     result_data:=ride_intelligence.summary(case when input->>'period'='today' then date_trunc('day',now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata' else now()-interval '24 hours' end);
     if target='get_failed_searches' then result_data:=result_data->'failed_by_area';elsif target='get_cancellations' then result_data:=result_data->'cancelled_by_area';end if;
   elsif target='notify_self' then
     current_row:=jsonb_build_object('action','Send one test notification to my Admin account','message','Alvzyo operations test');
   elsif target in ('get_pincode','get_fares','set_vehicle_fare','add_service_pincode','enable_service','disable_service') then
     if coalesce(input->>'pincode','')!~'^[1-9][0-9]{5}$' then raise exception 'Specify a valid six digit pincode';end if;
     select * into pin from public.service_area_pincodes where pincode=input->>'pincode' for update;
     if target='add_service_pincode' then
       if found then raise exception 'Pincode already exists';end if;
       area_id:=(input->>'area')::bigint;
       select jsonb_build_object('area',id,'city',city,'name',name,'new_inactive_pincode',input->>'pincode') into current_row from public.service_areas where id=area_id and is_active for share;
       if not found then raise exception 'Select an active service area before adding a pincode';end if;
     elsif pin.id is null or pin.archived_at is not null then raise exception 'Pincode unavailable';
     elsif target='get_pincode' then result_data:=jsonb_build_object('pincode',pin.pincode,'active',pin.is_active,'area',pin.service_area_id,'label',pin.label);
     else
       select * into vehicle from public.vehicle_categories where lower(code)=lower(input->>'vehicle') and is_active;
       if not found then raise exception 'Select a valid active vehicle';end if;
       select is_enabled into enabled from public.service_area_pincode_vehicles where pincode_id=pin.id and vehicle_category_id=vehicle.id for update;
       if target in ('enable_service','disable_service') then
         current_row:=jsonb_build_object('pincode',pin.pincode,'vehicle',vehicle.name,'before',coalesce(enabled,false),'after',target='enable_service');
       else
         select * into fare from public.fare_configs where pincode_id=pin.id and vehicle_category_id=vehicle.id and is_active and valid_from<=now() and (valid_until is null or valid_until>now()) order by valid_from desc limit 1 for update;
         if not found then raise exception 'No active pincode fare';end if;
         if target='get_fares' then result_data:=to_jsonb(fare)-'created_at';
         else
           amount:=(input->>'rate')::numeric;
           if amount is null or amount<=0 or amount>500 or round(amount,2)<>amount or not coalesce(enabled,false) then raise exception 'Check the rate and enabled vehicle';end if;
           current_row:=jsonb_build_object('pincode',pin.pincode,'vehicle',vehicle.name,'fare_id',fare.id,'INR_per_km_before',fare.per_km_rate,'INR_per_km_after',amount);
         end if;
       end if;
     end if;
   else raise exception 'Please specify a supported operation and one vehicle or pincode';end if;
   if cap is not null then
     if op='plan' then
       update ride_intelligence.audit set state='proposed',result=current_row where id=activity.id;
       return jsonb_build_object('confirmation',activity.id,'preview',current_row);
     end if;
     if activity.result is distinct from current_row then raise exception 'Data changed. Request a fresh preview';end if;
     if cap='fare' then
       result_data:=public.publish_pincode_fares(pin.id,jsonb_build_array(to_jsonb(fare)||jsonb_build_object('per_km_rate',amount)));
     elsif cap='service' then
       insert into public.service_area_pincode_vehicles(pincode_id,vehicle_category_id,is_enabled) values(pin.id,vehicle.id,target='enable_service')
       on conflict(pincode_id,vehicle_category_id) do update set is_enabled=excluded.is_enabled;
     elsif cap='pincode' then
       insert into public.service_area_pincodes(service_area_id,pincode,is_active) values(area_id,input->>'pincode',false) returning * into pin;
       insert into public.service_area_dispatch_configs(pincode_id)values(pin.id);
       insert into public.service_area_pincode_vehicles(pincode_id,vehicle_category_id,is_enabled)select pin.id,id,true from public.vehicle_categories where is_active;
     end if;
     result_data:=current_row;
   end if;
   update ride_intelligence.audit set state=case when cap='notification' then 'sending' else 'success' end,result=result_data where id=activity.id;
   return jsonb_build_object('result',result_data,'send',coalesce(cap='notification',false));
 exception when others then
   update ride_intelligence.audit set state='failed',result=jsonb_build_object('code',sqlstate,'reason',case when sqlstate='P0001' then sqlerrm else 'Validation failed' end) where id=activity.id;
   return jsonb_build_object('error',case when sqlstate='P0001' then sqlerrm else 'Validation failed. Check the selected data.' end);
 end;
end;
$$;
revoke all on function public.ride_ai_gateway from public,anon,authenticated;
grant execute on function public.ride_ai_gateway to service_role;

create function ride_intelligence.hourly() returns void language plpgsql security definer set search_path='' as $$
declare secret uuid;
begin
 select job_token into secret from ride_intelligence.settings where flags @> '{"master":true,"monitor":true}';
 if found then
  perform net.http_post(url:='https://czbelhtemzklcmssumpc.supabase.co/functions/v1/ride-ai',
    headers:=jsonb_build_object('Content-Type','application/json','X-Ride-Monitor',secret),body:='{}',timeout_milliseconds:=30000);
 end if;
end;
$$;
revoke all on function ride_intelligence.hourly from public,anon,authenticated;
select cron.schedule('alvzyo-ai-hourly','7 * * * *','select ride_intelligence.hourly()');
