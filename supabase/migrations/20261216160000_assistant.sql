alter table ride_intelligence.settings add column branding jsonb not null default
 '{"name":"Alvzyo AI","customer":"How can I help with your ride?","driver":"How can I help with driving?","admin":"How can I help today?","voice":"Welcome to Alvzyo","tone":"Friendly and concise"}';
update ride_intelligence.settings set flags=flags||'{"identity":false,"support_actions":false}';

create or replace function public.ride_ai_gateway(actor_id uuid, op text, args jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 recipients uuid[]; brand jsonb; flags_now jsonb; job uuid; is_admin boolean; cap text; activity ride_intelligence.audit%rowtype;
 t public.ride_support_tickets%rowtype; target text; input jsonb; result_data jsonb; current_row jsonb;
 pin public.service_area_pincodes%rowtype; vehicle public.vehicle_categories%rowtype; fare public.fare_configs%rowtype;
 followup text; prior_answer text; area_id bigint; amount numeric; enabled boolean; stamp timestamptz:=date_trunc('hour',now());
begin
 select flags,job_token,branding into flags_now,job,brand from ride_intelligence.settings for update;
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
     update ride_intelligence.audit set state=case when args->>'resolved'='true' then 'resolved' else 'escalated' end,result=jsonb_build_object('ticket',t.id,'ride',t.ride_id,'category',t.category,'role',t.app_role,'attempt',case when followup is null then 'triage' else 'follow-up' end,'disposition',left(args->>'answer',500)) where actor=actor_id and tool='support' and request=t.id::text and state='pending';
     insert into public.ride_support_messages(ticket_id,author_role,body) values(t.id,'admin','[AI] '||(brand->>'name')||' · '||case when args->>'answer'='How can I help?' then brand->>t.app_role else left(args->>'answer',900) end);
     update public.ride_support_tickets set status=case when args->>'resolved'='true' then 'resolved' else 'open' end,
       priority=case when args->>'urgent'='true' then 'urgent' else priority end,
       admin_unread=args->>'resolved'<>'true',updated_at=now() where id=t.id;
     return '{"saved":true}';
   end if;
 elsif not is_admin then raise exception 'Administrator required';
 elsif op='branding' then
   if jsonb_typeof(args) is distinct from 'object' or args-array['name','customer','driver','admin','voice','tone'] <> '{}'::jsonb or not args?'name'
      or exists(select from jsonb_each(args) where jsonb_typeof(value)<>'string' or length(btrim(value#>>'{}')) not between 1 and 120 or value#>>'{}' ~ '[[:cntrl:]]')
      or length(args->>'name')>32 then raise exception 'Invalid identity';end if;
   update ride_intelligence.settings set branding=brand||args;
   insert into ride_intelligence.audit(actor,tool,params,state,preview,result)values(actor_id,'manual_identity',args,'success',brand,brand||args);
   return '{"saved":true}';
 elsif op='panel' then
   return jsonb_build_object('branding',brand,'flags',flags_now,'areas',(select jsonb_agg(to_jsonb(s)) from (select id,name,city from public.service_areas where is_active order by id limit 30)s),
    'audit',(select jsonb_agg(to_jsonb(a)) from (select actor,created_at,request,tool,state,params,confirmation_required,confirmed_by,confirmed_at,preview,result from ride_intelligence.audit where tool<>'support' order by created_at desc limit 15)a),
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
   if op='ask' then return jsonb_build_object('id',activity.id,'branding',brand);end if;
   return jsonb_build_object('id',activity.id,'branding',brand,'category',t.category,'role',t.app_role,'question',left(coalesce(followup,t.subject||' '||t.description),1500),'previous',case when followup is not null then left(t.description,400)||' / '||prior_answer end,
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
 cap:=case target when 'notify_drivers' then 'notification' when 'reply_case' then 'support_actions' when 'rename_assistant' then 'identity' when 'set_vehicle_fare' then 'fare' when 'add_service_pincode' then 'pincode' when 'enable_service' then 'service' when 'disable_service' then 'service' when 'notify_self' then 'notification' end;
 update ride_intelligence.audit set tool=coalesce(target,'invalid'),params=coalesce(input,'{}'),confirmation_required=cap is not null,
   confirmed_by=case when op='confirm' then actor_id end,confirmed_at=case when op='confirm' then now() end where id=activity.id;
 begin
   if target='conversation' and input->>'answer' is null then raise exception 'Please clarify';end if;
   if cap is not null and flags_now->>cap is distinct from 'true' then raise exception 'Capability disabled';end if;
   if target in ('list_cases','get_case','get_ride_summary','get_failed_searches','get_cancellations','get_support_cases','get_driver_availability','get_matching_performance')
      and flags_now->>'operations' is distinct from 'true' then raise exception 'Operations analysis disabled';end if;
   if target='get_security_health' and flags_now->>'security' is distinct from 'true' then
     raise exception 'Security analysis disabled';
   end if;
   if target='notify_drivers' then
     if length(btrim(coalesce(input->>'body',''))) not between 2 and 240 then raise exception 'Specify a short message';end if;
     select array_agg(id order by id) into recipients from (
       select p.id from public.profiles p join public.driver_profiles d on d.user_id=p.id
       join public.service_area_pincodes s on s.id=d.active_pincode_id
       where s.pincode=input->>'pincode' and p.account_status='active'
         and d.availability_status='online' and d.verification_status='approved' limit 101
     ) audience;
     if coalesce(cardinality(recipients),0) not between 1 and 100 then raise exception 'Choose an area with 1 to 100 online drivers';end if;
     current_row:=jsonb_build_object('pincode',input->>'pincode','online_drivers',cardinality(recipients),
       'message',input->>'body','audience_hash',md5(recipients::text));
   elsif target='get_services' then
     select jsonb_agg(jsonb_build_object('vehicle',v.name,'enabled',sv.is_enabled)) into result_data
     from public.service_area_pincodes p join public.service_area_pincode_vehicles sv on sv.pincode_id=p.id
     join public.vehicle_categories v on v.id=sv.vehicle_category_id where p.pincode=input->>'pincode' and v.is_active;
   elsif target='list_cases' then
     select coalesce(jsonb_agg(to_jsonb(c)),'[]') into result_data from (
       select id,category,app_role,status,priority,created_at from public.ride_support_tickets
       where status in ('open','in_progress') order by created_at desc limit 10
     ) c;
   elsif target in ('get_case','reply_case') then
     select * into t from public.ride_support_tickets where id=(input->>'ticket')::uuid for update;
     if not found then raise exception 'Which case should I use?';end if;
     if target='get_case' then
       select jsonb_build_object('ticket',t.id,'subject',t.subject,'question',left(t.description,600),'messages',jsonb_agg(to_jsonb(m)))
       into result_data from (select author_role,left(body,400) body,created_at from public.ride_support_messages
         where ticket_id=t.id order by created_at desc limit 6)m;
     else
       if t.status not in ('open','in_progress') or length(btrim(coalesce(input->>'body',''))) not between 2 and 600
         then raise exception 'Select an open ticket and provide the reply';end if;
       current_row:=jsonb_build_object('ticket',t.id,'category',t.category,'updated',t.updated_at,'reply',input->>'body');
     end if;
   elsif target='rename_assistant' then
     if length(btrim(coalesce(input->>'name',''))) not between 1 and 32 or input->>'name' ~ '[[:cntrl:]]' then raise exception 'Choose a valid name';end if;
     current_row:=jsonb_build_object('previous',brand->>'name','new_name',input->>'name','scope','Customer, Driver and Admin');
   elsif target='conversation' then
     result_data:=to_jsonb(left(input->>'answer',700));
   elsif target='get_identity' then result_data:=brand;
   elsif target='get_ai_activity' then
     select coalesce(jsonb_agg(to_jsonb(a)), '[]') into result_data from (
       select created_at,tool,state,params,confirmed_at from ride_intelligence.audit
       where tool<>'support' and id<>activity.id and created_at>=case when input->>'period'='today'
         then date_trunc('day',now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata' else now()-interval '24 hours' end
       order by created_at desc limit 30
     ) a;
   elsif target='get_security_health' then
     select jsonb_build_object('failed_ai_operations',count(*) filter(where state='failed'),
       'expired_proposals',count(*) filter(where state='expired'),
       'permission_changes',count(*) filter(where tool='control'),
       'confirmed_changes',count(*) filter(where confirmed_at is not null))
     into result_data from ride_intelligence.audit where tool<>'support' and created_at>=case when input->>'period'='today'
       then date_trunc('day',now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata' else now()-interval '24 hours' end;
   elsif target='get_driver_availability' then
     select coalesce(jsonb_agg(to_jsonb(a)),'[]') into result_data from (
       select p.pincode,count(d.user_id) online_approved from public.service_area_pincodes p
       left join public.driver_profiles d on d.active_pincode_id=p.id and d.verification_status='approved' and d.availability_status='online'
       where p.is_active group by p.pincode order by count(d.user_id),p.pincode limit 20
     ) a;
   elsif target in ('get_matching_performance','get_ride_summary','get_failed_searches','get_cancellations') then
     result_data:=ride_intelligence.summary(case when input->>'period'='today' then date_trunc('day',now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata' else now()-interval '24 hours' end);
     if target='get_failed_searches' then result_data:=result_data->'failed_by_area';elsif target='get_cancellations' then result_data:=result_data->'cancelled_by_area';end if;
   elsif target='get_support_cases' then
     select coalesce(jsonb_agg(to_jsonb(c)),'[]') into result_data from (
       select category,app_role,status,count(*) as cases from public.ride_support_tickets
       where status in ('open','in_progress') and created_at>=case when input->>'period'='today' then date_trunc('day',now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata' else now()-interval '24 hours' end
       group by category,app_role,status order by count(*) desc limit 30
     ) c;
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
         if target='get_fares' then result_data:=(to_jsonb(fare)-'created_at')||jsonb_build_object('vehicle',vehicle.code,'pincode',pin.pincode);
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
       update ride_intelligence.audit set state='proposed',preview=current_row,result=current_row where id=activity.id;
       return jsonb_build_object('confirmation',activity.id,'preview',current_row);
     end if;
     if activity.result is distinct from current_row then raise exception 'Data changed. Request a fresh preview';end if;
     if cap='support_actions' then
       update public.ride_support_tickets set admin_response=input->>'body',admin_responded_at=now(),
         admin_responded_by=actor_id,status='waiting_for_customer',admin_unread=false,updated_at=now() where id=t.id;
     elsif cap='identity' then
       update ride_intelligence.settings set branding=brand||jsonb_build_object('name',input->>'name');
     elsif cap='fare' then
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
   update ride_intelligence.audit set state=case when cap='notification' then 'sending' else 'success' end,result=case when target='get_case' then input else result_data end where id=activity.id;
   return jsonb_build_object('result',result_data,'recipients',recipients,'summarize',target in ('get_ride_summary','get_matching_performance'),'send',coalesce(cap='notification',false));
 exception when others then
   update ride_intelligence.audit set state='failed',result=jsonb_build_object('code',sqlstate,'reason',case when sqlstate='P0001' then sqlerrm else 'Validation failed' end) where id=activity.id;
   return jsonb_build_object('error',case when sqlstate='P0001' then sqlerrm else 'Validation failed. Check the selected data.' end);
 end;
end;
$$;
revoke all on function public.ride_ai_gateway from public,anon,authenticated;
grant execute on function public.ride_ai_gateway to service_role;

