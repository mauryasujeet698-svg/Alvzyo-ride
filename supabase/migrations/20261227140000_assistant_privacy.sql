-- Keep the existing role-checked gateway, chat IDs and hourly cron entry.
alter table ride_intelligence.chats enable row level security;
alter table ride_intelligence.chat_turns enable row level security;
alter table ride_intelligence.settings add column limits jsonb not null default '{"admin":60,"customer":24,"driver":24,"daily":10000}';
update ride_intelligence.settings set flags=flags-'fare' where singleton;
update ride_intelligence.audit set state='expired' where state in ('pending','proposed') and tool in ('set_vehicle_fare','get_fares','get_quote_conversion');
create table ride_intelligence.memory (
 owner_id uuid not null references public.profiles(id) on delete cascade,
 audience text not null check(audience in ('admin','customer','driver')),
 slot text not null check(slot in ('language','detail','vehicle','plan','topic','resolution','pending','completed','report')),
 preference text not null check(preference in ('Hindi','English','Hinglish','short','detailed','bike','auto','mini','sedan','suv','parcel','support','documents','availability','tracking','notifications','cancellation','verification','booking','service','operations','security','daily','weekly','add_service_pincode','enable_service','disable_service','set_area','set_parcel','rename_assistant','reply_case')),
 source_id uuid, changed timestamptz not null default now(),primary key(owner_id,audience,slot)
);
create table ride_intelligence.health(
 at_time timestamptz not null default clock_timestamp(), audience text not null,
 outcome text not null, duration_ms integer not null check(duration_ms between 0 and 120000)
);
create index health_recent on ride_intelligence.health(at_time desc);
alter table ride_intelligence.health enable row level security;
alter table ride_intelligence.memory enable row level security;
revoke all on ride_intelligence.memory,ride_intelligence.health from public,authenticated,anon;
create index if not exists assistant_otp_window on public.ride_otp_attempts(attempted_at desc,driver_id);
create index if not exists assistant_owner_cases on public.ride_support_tickets(submitted_by,app_role,created_at desc);
create index if not exists assistant_recent_commands on ride_intelligence.audit(actor,tool,created_at desc);
create index if not exists assistant_pending_verification on public.driver_profiles(verification_status);
create index if not exists assistant_speed_window on public.driver_locations(recorded_at desc) where speed_mps>55;

-- The public mirror contains only non-secret configuration and a revision, never flags or tokens.
create table public.assistant_identity (
 singleton boolean primary key default true check(singleton), name text not null, revision bigint not null default 1
);
alter table public.assistant_identity enable row level security;
revoke all on public.assistant_identity from public,anon,authenticated;
grant select on public.assistant_identity to authenticated;
create policy read_assistant_identity on public.assistant_identity for select to authenticated using (true);
insert into public.assistant_identity(name) select coalesce(branding->>'name','Alvzyo AI') from ride_intelligence.settings;
create function ride_intelligence.sync_identity() returns trigger language plpgsql security definer set search_path='' as $$
begin
 update public.assistant_identity set name=new.branding->>'name',revision=revision+1 where singleton;
 return new;
end;$$;
revoke all on function ride_intelligence.sync_identity() from public,anon,authenticated;
create trigger assistant_identity_update after update of flags,branding on ride_intelligence.settings for each row execute function ride_intelligence.sync_identity();
do $$begin
 if exists(select from pg_publication where pubname='supabase_realtime') then
   alter publication supabase_realtime add table public.assistant_identity;
 end if;
end$$;

-- A closed vocabulary prevents private prose, secrets and instructions becoming durable preferences.
create function ride_intelligence.recall(who uuid, audience_key text, topic_key text) returns jsonb language sql stable set search_path='' as $$
 select coalesce(jsonb_object_agg(slot,preference),'{}') from (
  select slot,preference from ride_intelligence.memory
  where owner_id=who and audience=audience_key and changed>now()-interval '180 days'
  and (slot in ('language','detail','report','vehicle','plan','pending') or topic_key='all' or preference=topic_key)
  order by (preference=topic_key) desc,changed desc limit 9
 ) x
$$;
create function ride_intelligence.private_text(v text) returns boolean language sql immutable set search_path='' as $$
 select coalesce(v,'') ~* '(password|passcode|otp|verification code|ride pin|pickup pin|secret|token|bearer |api.?key|private key|https?://|@|[0-9]{7,}|[[:alnum:]_-]{28,}|credit|bank|wallet|bill(ing)?\y|fare|payout|payment|refund|debit|discount|settlement|earnings|subscription|upi\y|cvv|₹|किराया|भुगतान|पैसे|पासवर्ड|ओटीपी)'
$$;
create function ride_intelligence.signals() returns jsonb language sql stable set search_path='' as $$
 with events as (
 select customer_id,count(*) n,count(*) filter(where status='cancelled') c
 from public.rides where created_at>=now()-interval '24 hours' and customer_id is not null group by customer_id
 ), rules as (
 select 'accounts with 4+ cancellations' evidence,count(*) n from events where c>=4
 union all select 'accounts with 20+ requests',count(*) from events where n>=20
 union all select 'drivers with 5+ failed ride verifications',count(*) from (
 select driver_id from public.ride_otp_attempts where attempted_at>=now()-interval '24 hours' and not succeeded group by driver_id having count(*)>=5) a
 union all select 'latest speed above 55 m/s (possible GPS error)',count(*) from public.driver_locations where recorded_at>=now()-interval '24 hours' and speed_mps>55
 union all select 'areas with 3+ unsuccessful searches',count(*) from (select pincode_id from public.rides where created_at>=now()-interval '24 hours' and status='no_driver_found' group by pincode_id having count(*)>=3) b
 union all select 'admins with 10+ settings changes',count(*) from (select actor from ride_intelligence.audit where created_at>=now()-interval '24 hours' and tool='control' group by actor having count(*)>=10) a
 union all select outcome,count(*) from ride_intelligence.health where at_time>=now()-interval '24 hours' and outcome in ('denied','injection','quota','provider_error') group by outcome
 union all select 'FCM rejected',coalesce(sum(rejected),0)::bigint from ride_intelligence.push_counts where bucket>=now()-interval '24 hours'
 )
 select jsonb_build_object('as_of',now(),'window_hours',24,'classification','Review signals only. No fraud determination.',
 'signals',coalesce(jsonb_agg(jsonb_build_object('evidence',evidence,'count',n,'severity',case when n>=10 then 'high' else 'review' end)) filter(where n>0),'[]'),
 'edge_p95_ms',(select percentile_disc(.95) within group(order by duration_ms) from ride_intelligence.health where at_time>=now()-interval '24 hours' and duration_ms>0))
 from rules
$$;

CREATE OR REPLACE FUNCTION ride_intelligence.summary(since_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 with windowed as materialized (
 select r.status,r.pincode_id,r.accepted_at,r.created_at,r.started_at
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
 'failed_by_area',coalesce((select jsonb_agg(to_jsonb(g)) from (select * from grouped where failed>0 order by failed desc,pincode limit 10)g),'[]'),
 'cancelled_by_area',coalesce((select jsonb_agg(to_jsonb(g)) from (select * from grouped where cancelled>0 order by cancelled desc,pincode limit 10)g),'[]'),
 'support',coalesce((select jsonb_object_agg(category,n) from (select category,count(*) n from public.ride_support_tickets where created_at>=since_at group by category order by n desc limit 8) t),'{}'))
 from windowed;
$function$
;

create or replace function ride_intelligence.hourly() returns void language plpgsql security definer set search_path='' as $$
declare cfg jsonb; snap jsonb; alerts jsonb; stamp timestamptz:=date_trunc('hour',now()); warn boolean;
begin
 if not pg_try_advisory_xact_lock(34117221) then return;end if;
 delete from ride_intelligence.health where at_time<now()-interval '14 days';
 delete from ride_intelligence.memory where changed<now()-interval '180 days';
 delete from ride_intelligence.reports where bucket<now()-interval '30 days';
 delete from ride_intelligence.chats where changed<now()-interval '180 days';
 update ride_intelligence.audit set request=null,params='{}',preview=null,result=null
 where created_at<now()-interval '180 days' and (request is not null or result is not null or params<>'{}');
 select flags into cfg from ride_intelligence.settings where singleton;
 if not cfg @> '{"master":true,"monitor":true}' then return;end if;
 snap:=ride_intelligence.summary(now()-interval '24 hours');
 alerts:=ride_intelligence.signals();
 warn:=jsonb_array_length(alerts->'signals')>0 and cfg @> '{"alerts":true,"security":true}';
 insert into ride_intelligence.reports(bucket,metrics,insight,severity,alert_key)
 values(stamp,snap||jsonb_build_object('checked',clock_timestamp(),'review',alerts),
 format('%s requests, %s completed, %s cancelled, %s unmatched in 24 hours.',snap->>'requests',snap->>'completed',snap->>'cancelled',snap->>'failed'),
 case when warn then 'warning' else 'info' end,'operations')
 on conflict(bucket) do update set metrics=excluded.metrics,insight=excluded.insight,severity=excluded.severity,alert_key=excluded.alert_key;
end;$$;

-- Only coarse, bounded timing and outcome labels are accepted from the Edge worker.
create function public.assistant_health(kind text,outcome_key text,ms integer) returns void
 language plpgsql security definer set search_path='' as $$
begin
 if kind in ('ask','support','history','confirm') and outcome_key in ('ok','denied','injection','quota','provider_error') then
  insert into ride_intelligence.health(audience,outcome,duration_ms) values(kind,outcome_key,least(120000,greatest(0,ms)));
 end if;
end;$$;
revoke all on function public.assistant_health from public,anon,authenticated;
grant execute on function public.assistant_health to service_role;
revoke all on function ride_intelligence.signals(),ride_intelligence.recall(uuid,text,text),ride_intelligence.private_text(text) from public,anon,authenticated;

CREATE OR REPLACE FUNCTION public.ride_ai_gateway(actor_id uuid, op text, args jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 cid uuid; memory jsonb; recipients uuid[]; brand jsonb; flags_now jsonb; job uuid; is_admin boolean; cap text; activity ride_intelligence.audit%rowtype;
 t public.ride_support_tickets%rowtype; target text; input jsonb; result_data jsonb; current_row jsonb;
 pin public.service_area_pincodes%rowtype; vehicle public.vehicle_categories%rowtype; 
 followup text; prior_answer text; area_id bigint; amount numeric; enabled boolean; stamp timestamptz:=date_trunc('hour',now());
begin
 select flags,job_token,branding into flags_now,job,brand from ride_intelligence.settings where singleton;
 if op in ('toggle','branding','confirm') or (op='plan' and args->>'tool' in ('enable_service','disable_service')) then
  select flags,branding into flags_now,brand from ride_intelligence.settings where singleton for update;
 end if;
 if not exists(select 1 from public.profiles where id=actor_id and account_status='active') then raise exception 'Active account required';end if;
 select exists(select 1 from public.user_roles where user_id=actor_id and role='admin') into is_admin;
 if op in ('recall','remember','forget','reset','personal') then
   cap:=args->>'role';
   if cap is null or cap not in ('customer','driver','admin') or not exists(select from public.user_roles where user_id=actor_id and role::text=cap) then raise exception 'Role required'; end if;
   if cap in ('customer','driver') and op in ('remember','personal') and not exists(
     select from public.ride_support_tickets where id=(args->>'source')::uuid and submitted_by=actor_id and app_role::text=cap
   ) then raise exception 'Case required';end if;
   if cap='admin' and op='remember' and not exists(select from ride_intelligence.chats where owner_id=actor_id and id=(args->>'source')::uuid) then raise exception 'Chat required';end if;
   if op in ('remember','personal') and not (flags_now @> '{"master":true}' and flags_now->>(case when cap='admin' then 'assistant' else cap end)='true') then return '{"error":"Assistant disabled"}';end if;
   if op='remember' then
    insert into ride_intelligence.memory(owner_id,audience,slot,preference,source_id)
      values(actor_id,cap,args->>'slot',args->>'value',(args->>'source')::uuid)
      on conflict(owner_id,audience,slot) do update set preference=excluded.preference,source_id=excluded.source_id,changed=clock_timestamp();
   elsif op in ('forget','reset') then
    delete from ride_intelligence.memory where owner_id=actor_id and audience=cap and (op='reset' or slot=args->>'slot');
   elsif op='personal' then
    if cap='admin' then raise exception 'Use operations';end if;
    if args->>'topic'='service' and args->>'pincode' ~ '^[1-9][0-9]{5}$' then
     select jsonb_build_object('active',s.is_active and a.is_active,'services',coalesce(jsonb_agg(v.code) filter(where v.is_active and pv.is_enabled and s.is_active and a.is_active),'[]'),
     'parcel',coalesce(bool_or(pv.parcel_enabled and pv.is_enabled and v.is_active and s.is_active and a.is_active),false)) into result_data
     from public.service_area_pincodes s join public.service_areas a on a.id=s.service_area_id
     left join public.service_area_pincode_vehicles pv on pv.pincode_id=s.id left join public.vehicle_categories v on v.id=pv.vehicle_category_id
     where s.archived_at is null and s.pincode=args->>'pincode' group by s.id,s.is_active,a.is_active;
    elsif args->>'topic'='support' then
     select jsonb_agg(to_jsonb(x)) into result_data from (select status,created_at from public.ride_support_tickets where submitted_by=actor_id and app_role::text=cap and id<>(args->>'source')::uuid order by created_at desc limit 4)x;
    elsif cap='driver' and args->>'topic' in ('documents','verification','availability') then
     select jsonb_build_object('availability',availability_status,'verification',verification_status,'documents',
      (select jsonb_agg(to_jsonb(x)) from (select document_type,verification_status from public.driver_documents where driver_id=actor_id limit 12)x)) into result_data from public.driver_profiles where user_id=actor_id;
    elsif args->>'topic' in ('tracking','cancellation','booking') then
     select jsonb_agg(to_jsonb(x)) into result_data from (select status,created_at from public.rides
       where ((cap='customer' and customer_id=actor_id) or (cap='driver' and driver_id=actor_id))
       order by created_at desc limit 4)x;
    end if;
    return jsonb_build_object('verified',result_data);
   end if;
   return jsonb_build_object('saved',true,'memory',ride_intelligence.recall(actor_id,cap,coalesce(args->>'topic','all')));
 end if;
 if op in ('support','reply') then
   select * into t from public.ride_support_tickets where id=(args->>'ticket')::uuid and submitted_by=actor_id for update;
   if not found or t.status not in ('open','in_progress') or t.assigned_to is not null or t.admin_responded_at is not null or coalesce(t.updated_at,t.created_at)<now()-interval '10 minutes'
     then return '{}';end if;
   if t.status='in_progress' then
     if args->>'message' is null or (args->>'message')::uuid is distinct from
      (select id from public.ride_support_messages where ticket_id=t.id order by created_at desc,id desc limit 1) then return '{}';end if;
     select body into followup from public.ride_support_messages where ticket_id=t.id and author_role='owner' and id=(args->>'message')::uuid;
     select body into prior_answer from public.ride_support_messages where ticket_id=t.id and author_role='admin' and body like '[AI] %' order by created_at desc,id desc limit 1;
     if followup is null or prior_answer is null then return '{}';end if;
   elsif exists(select 1 from public.ride_support_messages where ticket_id=t.id) then return '{}';end if;
   cap:=t.app_role;
   if args->>'appRole' is not null and args->>'appRole'<>cap then raise exception 'Role required';end if;
   if cap not in ('customer','driver') or not exists(select from public.user_roles where user_id=actor_id and role::text=cap) then raise exception 'Role required';end if;
   if not (flags_now->>'master'='true' and flags_now->>cap='true') then return '{}';end if;
   if op='reply' then
     update ride_intelligence.triage set disposition=case when args->>'resolved'='true' then 'resolved' else 'escalated' end
       where ticket=t.id and disposition='pending';
     if not found then return '{}';end if;
     update ride_intelligence.audit set state=case when args->>'resolved'='true' then 'resolved' else 'escalated' end,result=jsonb_build_object('ticket',t.id,'ride',t.ride_id,'category',t.category,'role',t.app_role,'attempt',case when followup is null then 'triage' else 'follow-up' end,'disposition',args->'resolved') where actor=actor_id and tool='support' and request=t.id::text and state='pending';
     if args->>'topic' in ('booking','tracking','verification','availability','support','service','documents','notifications','cancellation') then
       insert into ride_intelligence.memory(owner_id,audience,slot,preference,source_id) values(actor_id,cap,case when args->>'resolved'='true' then 'resolution' else 'pending' end,args->>'topic',t.id)
        on conflict(owner_id,audience,slot) do update set preference=excluded.preference,source_id=excluded.source_id,changed=clock_timestamp();
       if args->>'resolved'='true' then delete from ride_intelligence.memory where owner_id=actor_id and audience=cap and slot='pending' and source_id=t.id; end if;
     end if;
     insert into public.ride_support_messages(ticket_id,author_role,body) values(t.id,'admin','[AI] '||(brand->>'name')||' · '||left(args->>'answer',900));
     update public.ride_support_tickets set status=case when args->>'resolved'='true' then 'resolved' else 'open' end,
       priority=case when args->>'urgent'='true' then 'urgent' else priority end,
       admin_unread=args->>'resolved'<>'true',updated_at=now() where id=t.id;
     return '{"saved":true}';
   end if;
 elsif not is_admin then raise exception 'Administrator required';
 
 elsif op='history' then
   cid:=nullif(args->>'chat','')::uuid;
   if coalesce((args->>'offset')::int,0) not between 0 and 5000 or length(args->>'search')>100 then return '{"error":"Invalid page"}';end if;
   if args->>'mode'='list' then
     return jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(q)) from (
      select c.id,case when ride_intelligence.private_text(c.title) then 'Private conversation' else c.title end title,c.changed,(select case when ride_intelligence.private_text(a.request) then 'Private request' else left(a.request,100) end from ride_intelligence.chat_turns m
       join ride_intelligence.audit a on a.id=m.turn_id and a.actor=actor_id where m.chat=c.id order by m.seq desc limit 1) as preview
      from ride_intelligence.chats c where c.owner_id=actor_id and
       (position(lower(coalesce(args->>'search','')) in lower(c.title))>0 or exists(
         select 1 from ride_intelligence.chat_turns m join ride_intelligence.audit a on a.id=m.turn_id and a.actor=actor_id
          where m.chat=c.id and position(lower(args->>'search') in lower(a.request))>0))
      order by c.changed desc,c.id limit 20 offset greatest(0,coalesce((args->>'offset')::int,0))) q),'[]'::jsonb));
   end if;
   perform 1 from ride_intelligence.chats where owner_id=actor_id and id=cid for update;
   if not found then return '{"error":"Chat unavailable"}';end if;
   if args->>'mode'='rename' then
     if ride_intelligence.private_text(args->>'title') then return '{"error":"Choose a non-sensitive title"}';end if;
     update ride_intelligence.chats set title=left(trim(args->>'title'),80) where id=cid;
   elsif args->>'mode'='delete' then
     update ride_intelligence.audit set state='expired' where actor=actor_id and state in ('pending','proposed')
       and id in(select turn_id from ride_intelligence.chat_turns where chat=cid);
     delete from ride_intelligence.memory where owner_id=actor_id and audience='admin' and source_id=cid;
     update ride_intelligence.audit set request=null,result=null,preview=null,params='{}' where actor=actor_id and id in(select turn_id from ride_intelligence.chat_turns where chat=cid);
     delete from ride_intelligence.chats where id=cid;
   elsif args->>'mode'='open' then
     return jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(q)) from (
       select case when ride_intelligence.private_text(a.request) then 'Private request' else a.request end request,a.state,a.created_at,
         case when a.tool in ('get_case','get_fares','get_quote_conversion','set_vehicle_fare','get_security_health','get_ai_activity','get_matching_performance','get_ride_summary') or ride_intelligence.private_text(a.result::text) then to_jsonb('Historical action. Request current data.'::text) else a.result end result,a.tool from ride_intelligence.chat_turns m join ride_intelligence.audit a on a.id=m.turn_id
       where m.chat=cid and a.actor=actor_id order by m.seq desc limit 40 offset greatest(0,coalesce((args->>'offset')::int,0))) q),'[]'::jsonb));
   else return '{"error":"Unknown chat operation"}';end if;
   return '{"saved":true}';
 elsif op='branding' then
   if ride_intelligence.private_text(args::text) or jsonb_typeof(args) is distinct from 'object' or args-array['name','customer','driver','admin','voice','tone','description','reportStyle'] <> '{}'::jsonb or not args?'name'
      or exists(select from jsonb_each(args) where jsonb_typeof(value)<>'string' or length(btrim(value#>>'{}')) not between 1 and 120 or value#>>'{}' ~ '[[:cntrl:]]')
      or length(args->>'name')>32 then raise exception 'Invalid identity';end if;
   update ride_intelligence.settings set branding=brand||args where singleton is true;
   insert into ride_intelligence.audit(actor,tool,params,state,preview,result)values(actor_id,'manual_identity',args,'success',brand,brand||args);
   return '{"saved":true}';
 elsif op='panel' then
   return jsonb_build_object('branding',brand,'flags',flags_now,'areas',(select jsonb_agg(to_jsonb(s)) from (select id,name,city from public.service_areas where is_active order by id limit 30)s),
    'audit',(select jsonb_agg(to_jsonb(a)) from (select created_at,tool,state,confirmed_at from ride_intelligence.audit where actor=actor_id and tool<>'support' order by created_at desc limit 15)a),
    'monitoringConfigured',exists(select from cron.job where jobname='alvzyo-ai-hourly' and active),
    'report',case when flags_now @> '{"master":true,"monitor":true}' then
      (select jsonb_build_object('checked',metrics->'checked','summary',insight,'severity',severity,
       'review',case when flags_now @> '{"security":true}' then metrics->'review' end)
       from ride_intelligence.reports where metrics?'checked' order by bucket desc limit 1) end);
  elsif op='toggle' then
   if args->>'key'='monitor' and args->>'value'='true' then
     if flags_now->>'master'<>'true' then return '{"error":"Enable Master AI first."}';end if;
     if not exists(select from cron.job where jobname='alvzyo-ai-hourly' and active) then return '{"error":"Hourly monitoring job unavailable."}';end if;
   end if;
   if not(flags_now ? (args->>'key')) or jsonb_typeof(args->'value') is distinct from 'boolean' then raise exception 'Invalid control';end if;
   update ride_intelligence.settings set flags=flags||jsonb_build_object(args->>'key',args->'value') where singleton is true;
   if args->>'key' in ('master','monitor') and args->>'value'='true' then perform ride_intelligence.hourly();end if;
   update ride_intelligence.audit set state='expired' where state='proposed';
   insert into ride_intelligence.audit(actor,tool,params,state)values(actor_id,'control',args,'success');
   return '{"saved":true}';
 elsif not(flags_now @> '{"master":true,"assistant":true}') then return '{"error":"AI Assistant is disabled"}';
 end if;
 if op in ('support','ask') then
   perform pg_advisory_xact_lock(hashtext(actor_id::text));
   if op='ask' then
    cap:='admin';
    if ride_intelligence.private_text(args->>'request') then return '{"error":"Use the authorized screen or support for private or financial requests."}';end if;
    if exists(select from ride_intelligence.chat_turns m join ride_intelligence.audit a on a.id=m.turn_id where a.actor=actor_id and m.nonce=(args->>'nonce')::uuid) then return '{"error":"Already submitted. Open History to check the result."}';end if;
   end if;
   if (select count(*) from ride_intelligence.audit where actor=actor_id and created_at>now()-interval '1 hour'
       and (case when cap='admin' then tool<>'support' else tool='support' and params->>'role'=cap end)) >=
        (select (limits->>cap)::int from ride_intelligence.settings)
     or (select count(*) from ride_intelligence.audit where created_at>now()-interval '24 hours') >=
       (select (limits->>'daily')::int from ride_intelligence.settings) then
     return '{"error":"AI limit reached","retryMinutes":60}';end if;
   if op='support' then
      if followup is null then
        insert into ride_intelligence.triage(ticket,disposition)values(t.id,'pending')on conflict do nothing;
      else
        update ride_intelligence.triage set disposition='pending',processed_at=now() where ticket=t.id and disposition='resolved';
      end if;
      if not found then return '{}';end if;
   end if;
   insert into ride_intelligence.audit(actor,tool,params,request,state) values(actor_id,op,jsonb_build_object('role',cap),case when op='ask' then left(args->>'request',600) else t.id::text end,'pending')returning * into activity;
   
 if op='ask' then
   cid:=(args->>'chat')::uuid;
   if cid is not null then
     if (args->>'nonce') is null then raise exception 'Missing turn identifier'; end if;
     if args->>'continuing'='true' and not exists(select from ride_intelligence.chats where id=cid and owner_id=actor_id) then raise exception 'Chat unavailable';end if;
     insert into ride_intelligence.chats(id,owner_id,title) values(cid,actor_id,left(trim(activity.request),80)) on conflict do nothing;
     update ride_intelligence.chats set changed=clock_timestamp() where id=cid and owner_id=actor_id;
     if not found then raise exception 'Administrator required';end if;
     select jsonb_agg(to_jsonb(q) order by q.seq) into memory from (
       select m.seq,case when ride_intelligence.private_text(a.request) then '' else a.request end request,a.tool,a.state,case when a.tool='conversation' and not ride_intelligence.private_text(a.result::text) then left(a.result#>>'{}',240) end as reply
       from ride_intelligence.chat_turns m join ride_intelligence.audit a on a.id=m.turn_id
       where m.chat=cid and a.actor=actor_id order by m.seq desc limit 5) q;
     update ride_intelligence.audit set state='expired' where actor=actor_id and state in ('pending','proposed')
       and id in(select turn_id from ride_intelligence.chat_turns where chat=cid);
     insert into ride_intelligence.chat_turns(chat,turn_id,nonce)values(cid,activity.id,(args->>'nonce')::uuid);
   end if;
   return jsonb_build_object('id',activity.id,'branding',brand,'memory',memory,'categories',
     (select jsonb_agg(code order by code) from public.vehicle_categories where is_active));
 end if;
   return jsonb_build_object('id',activity.id,'branding',brand,'category',t.category,'role',t.app_role,'question',left(coalesce(followup,t.subject||' '||t.description),1500),'previous',case when followup is not null then left(t.description,400)||' / '||prior_answer end,
    'ownerHistory',case when followup is not null then
       jsonb_build_array(t.subject||' '||t.description) ||
         coalesce((select jsonb_agg(body order by created_at,id) from (select left(body,320) as body,created_at,id from public.ride_support_messages
           where ticket_id=t.id and author_role='owner' and id<>(args->>'message')::uuid order by created_at desc,id desc limit 4) hist),'[]'::jsonb) end,
     'length',length(coalesce(followup,t.description)),'attachment',t.attachment_path is not null,'linkedRide',t.ride_id,'ride',(select jsonb_build_object('status',status) from public.rides where id=t.ride_id and ((cap='customer' and actor_id=customer_id) or (cap='driver' and actor_id=driver_id))));
 end if;
 if op not in ('plan','confirm','failed','sent') then raise exception 'Unknown operation';end if;
 select * into activity from ride_intelligence.audit where id=(args->>'id')::uuid and actor=actor_id and created_at>now()-interval '5 minutes' for update;
 if not found then return '{"error":"Request expired"}';end if;
 if op in ('sent','failed') and activity.state in ('pending','sending') then
   update ride_intelligence.audit set result=jsonb_build_object('message',left(args->>'message',120)),state=case when op='sent' and state='sending' then 'success' else 'failed' end where id=activity.id;
   return '{}';
 end if;
 if op='plan' and activity.state='pending' and activity.tool='ask' then
   target:=args->>'tool'; input:=args->'params';
 elsif op='confirm' and activity.state='proposed' then
   
   if exists(select 1 from ride_intelligence.chat_turns where turn_id=activity.id and chat is distinct from (args->>'chat')::uuid)
   then return '{"error":"Confirmation belongs to another conversation"}'; end if;
   target:=activity.tool;input:=activity.params;
 else return '{"error":"Request already handled"}';end if;
 cap:=case target when 'notify_drivers' then 'notification' when 'reply_case' then 'support_actions' when 'rename_assistant' then 'identity' when 'set_area' then 'service' when 'set_parcel' then 'service' when 'add_service_pincode' then 'pincode' when 'enable_service' then 'service' when 'disable_service' then 'service' when 'notify_self' then 'notification' end;
 update ride_intelligence.audit set tool=coalesce(target,'invalid'),params=coalesce(input,'{}'),confirmation_required=op='confirm',
   confirmed_by=case when op='confirm' then actor_id end,confirmed_at=case when op='confirm' then now() end where id=activity.id;
 begin
   if ride_intelligence.private_text(coalesce(input->>'answer',input->>'body',input->>'name')) then raise exception 'Use official support for private information';end if;
   if target='conversation' and input->>'answer' is null then raise exception 'Please clarify';end if;
   if cap is not null and flags_now->>cap is distinct from 'true' then raise exception 'Capability disabled';end if;
   if target in ('pending_verifications','list_cases','get_case','get_ride_summary','get_failed_searches','get_cancellations','get_support_cases','get_driver_availability','get_matching_performance')
      and flags_now->>'operations' is distinct from 'true' then raise exception 'Operations analysis disabled';end if;
   if target='get_security_health' and flags_now->>'security' is distinct from 'true' then
     raise exception 'Security analysis disabled';
   end if;
   if target='ops_overview' then
     if flags_now->>'operations' is distinct from 'true' then raise exception 'Operations analysis disabled';end if;
     result_data:=jsonb_build_object('journeys',ride_intelligence.summary(now()-interval '24 hours'),
     'online_drivers',(select count(*) from public.driver_profiles where verification_status='approved' and availability_status='online'),
     'open_support',(select count(*) from public.ride_support_tickets where status in ('open','in_progress')));
   elsif target='pending_verifications' then
     select jsonb_build_object('pending_drivers',count(*) filter(where verification_status::text like 'pending%'),'under_review',count(*) filter(where verification_status::text like '%review%')) into result_data from public.driver_profiles;
   elsif target='notify_drivers' then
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
     select jsonb_agg(jsonb_build_object('vehicle',v.name,'active_area',p.is_active,'enabled',sv.is_enabled and p.is_active,'parcel',sv.parcel_enabled and sv.is_enabled and p.is_active)) into result_data
     from public.service_area_pincodes p join public.service_area_pincode_vehicles sv on sv.pincode_id=p.id
     join public.vehicle_categories v on v.id=sv.vehicle_category_id where p.pincode=input->>'pincode' and p.archived_at is null and v.is_active;
   elsif target='list_cases' then
     select coalesce(jsonb_agg(to_jsonb(c)),'[]') into result_data from (
       select id,category,app_role,status,priority,created_at from public.ride_support_tickets
       where status in ('open','in_progress') order by created_at desc limit 10
     ) c;
   elsif target in ('get_case','reply_case') then
     select * into t from public.ride_support_tickets where id=(input->>'ticket')::uuid for update;
     if not found then raise exception 'Which case should I use?';end if;
     if target='get_case' then
       result_data:=jsonb_build_object('ticket',t.id,'category',t.category,'status',t.status,'priority',t.priority,'updated',t.updated_at);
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
       select created_at,tool,state,confirmed_at from ride_intelligence.audit where actor=actor_id and tool<>'support' and id<>activity.id order by created_at desc limit 20) a;
   elsif target='get_security_health' then
     result_data:=ride_intelligence.signals();
   elsif target='get_driver_availability' then
     select coalesce(jsonb_agg(to_jsonb(a)),'[]') into result_data from (
       select p.pincode,count(d.user_id) online_approved from public.service_area_pincodes p
       left join public.driver_profiles d on d.active_pincode_id=p.id and d.verification_status='approved' and d.availability_status='online'
       where p.is_active and (nullif(input->>'locality','') is null or p.pincode=input->>'locality' or exists(
   select 1 from public.service_areas sa where sa.id=p.service_area_id and sa.is_active
    and lower(input->>'locality') in (lower(sa.city),lower(sa.name)))) group by p.pincode order by count(d.user_id),p.pincode limit 20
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
   elsif target in ('get_pincode','set_area','set_parcel','add_service_pincode','enable_service','disable_service') then
     if coalesce(input->>'pincode','')!~'^[1-9][0-9]{5}$' then raise exception 'Specify a valid six digit pincode';end if;
     select * into pin from public.service_area_pincodes where pincode=input->>'pincode' for update;
     if target='add_service_pincode' then
       if found then raise exception 'Pincode already exists';end if;
       area_id:=(input->>'area')::bigint;
       select jsonb_build_object('area',id,'city',city,'name',name,'new_inactive_pincode',input->>'pincode') into current_row from public.service_areas where id=area_id and is_active for share;
       if not found then raise exception 'Select an active service area before adding a pincode';end if;
     elsif pin.id is null or pin.archived_at is not null then raise exception 'Pincode unavailable';
     
 elsif target in ('set_area','set_parcel') then
   if jsonb_typeof(input->'enabled') is distinct from 'boolean' then raise exception 'Specify enable or disable';end if;
   if target='set_area' then
     current_row:=jsonb_build_object('pincode',pin.pincode,'before',pin.is_active,'after',input->'enabled','scope','All new bookings in this pincode');
   else
     perform 1 from public.service_area_pincode_vehicles where pincode_id=pin.id for update;
     select jsonb_build_object('pincode',pin.pincode,'after',input->'enabled','parcel_categories',jsonb_agg(jsonb_build_object('id',v.id,'vehicle',v.name,'before',s.parcel_enabled) order by v.id))
     into current_row from public.service_area_pincode_vehicles s join public.vehicle_categories v on v.id=s.vehicle_category_id
     where s.pincode_id=pin.id and v.is_active and s.is_enabled and (input->>'vehicle' is null or v.code=input->>'vehicle');
     if current_row->>'parcel_categories' is null then raise exception 'No eligible vehicles';end if;
   end if;
 elsif target in ('enable_service','disable_service') and input ? 'vehicles' then
   if jsonb_typeof(input->'vehicles') <> 'array' or jsonb_array_length(input->'vehicles')=0 then raise exception 'Specify categories'; end if;
   perform 1 from public.service_area_pincode_vehicles where pincode_id=pin.id for update;
   select jsonb_build_object('pincode',pin.pincode,'active',pin.is_active,'categories',
     jsonb_agg(jsonb_build_object('id',v.id,'name',v.name,'code',v.code,'before',coalesce(s.is_enabled,false),'after',target='enable_service') order by v.id))
   into current_row from public.vehicle_categories v left join public.service_area_pincode_vehicles s on s.pincode_id=pin.id and s.vehicle_category_id=v.id
   where v.is_active and (input->'vehicles'='["*"]'::jsonb or (input->'vehicles') ? lower(v.code));
   if current_row->>'categories' is null or (input->'vehicles'<>'["*"]'::jsonb and jsonb_array_length(current_row->'categories')<>jsonb_array_length(input->'vehicles')) then raise exception 'Unknown or duplicate category. Check active vehicles';end if;
 elsif target='get_pincode' then result_data:=jsonb_build_object('pincode',pin.pincode,'active',pin.is_active,'area',pin.service_area_id,'label',pin.label);
     else
       select * into vehicle from public.vehicle_categories where lower(code)=lower(input->>'vehicle') and is_active;
       if not found then raise exception 'Select a valid active vehicle';end if;
       select is_enabled into enabled from public.service_area_pincode_vehicles where pincode_id=pin.id and vehicle_category_id=vehicle.id for update;
       if target in ('enable_service','disable_service') then
         current_row:=jsonb_build_object('pincode',pin.pincode,'vehicle',vehicle.name,'before',coalesce(enabled,false),'after',target='enable_service');
       else
         raise exception 'Unsupported operation';
       end if;
     end if;
   else raise exception 'Please specify a supported operation and one vehicle or pincode';end if;
   if cap is not null then
     if op='plan' and not coalesce((target in ('enable_service','disable_service') and not input?'vehicles'
        and pin.is_active and activity.request ~* ('^'||split_part(target,'_',1)||' '||vehicle.code||'( rides| service)? (in|for) '||pin.pincode||'[.!]?$')
        and vehicle.code ~ '^[a-z0-9_]+$' and exists(select from ride_intelligence.chat_turns where turn_id=activity.id)),false) then
       update ride_intelligence.audit set state='proposed',confirmation_required=true,preview=current_row,result=current_row where id=activity.id;
       return jsonb_build_object('confirmation',activity.id,'preview',current_row);
     end if;
     if op='confirm' and activity.result is distinct from current_row then raise exception 'Data changed. Request a fresh preview';end if;
     if cap='support_actions' then
       update public.ride_support_tickets set admin_response=input->>'body',admin_responded_at=now(),
         admin_responded_by=actor_id,status='waiting_for_customer',admin_unread=false,updated_at=now() where id=t.id;
     elsif cap='identity' then
       update ride_intelligence.settings set branding=brand||jsonb_build_object('name',input->>'name') where singleton is true;
     elsif target='set_area' then
       update public.service_area_pincodes set is_active=(input->>'enabled')::boolean where id=pin.id returning is_active into enabled;
       if enabled is distinct from (input->>'enabled')::boolean then raise exception 'Area verification failed';end if;
     elsif target='set_parcel' then
       update public.service_area_pincode_vehicles set parcel_enabled=(input->>'enabled')::boolean
       where pincode_id=pin.id and vehicle_category_id in (select (v->>'id')::bigint from jsonb_array_elements(current_row->'parcel_categories') v);
       if exists(select 1 from jsonb_array_elements(current_row->'parcel_categories') v left join public.service_area_pincode_vehicles s on s.pincode_id=pin.id and s.vehicle_category_id=(v->>'id')::bigint where s.parcel_enabled is distinct from (input->>'enabled')::boolean) then raise exception 'Parcel verification failed';end if;
  elsif cap='service' and input ? 'vehicles' then
   insert into public.service_area_pincode_vehicles(pincode_id,vehicle_category_id,is_enabled)
   select pin.id,(v->>'id')::bigint,target='enable_service' from jsonb_array_elements(current_row->'categories') v
   on conflict(pincode_id,vehicle_category_id) do update set is_enabled=excluded.is_enabled;
   if exists(select 1 from jsonb_array_elements(current_row->'categories') v left join public.service_area_pincode_vehicles s on s.pincode_id=pin.id and s.vehicle_category_id=(v->>'id')::bigint where s.is_enabled is distinct from (target='enable_service')) then raise exception 'Service verification failed'; end if;
 elsif cap='service' then
       insert into public.service_area_pincode_vehicles(pincode_id,vehicle_category_id,is_enabled) values(pin.id,vehicle.id,target='enable_service')
       on conflict(pincode_id,vehicle_category_id) do update set is_enabled=excluded.is_enabled;
       if not exists(select from public.service_area_pincode_vehicles where pincode_id=pin.id and vehicle_category_id=vehicle.id and is_enabled=(target='enable_service')) then raise exception 'Service verification failed';end if;
     elsif cap='pincode' then
       insert into public.service_area_pincodes(service_area_id,pincode,is_active) values(area_id,input->>'pincode',false) returning * into pin;
       insert into public.service_area_dispatch_configs(pincode_id)values(pin.id);
       insert into public.service_area_pincode_vehicles(pincode_id,vehicle_category_id,is_enabled)select pin.id,id,true from public.vehicle_categories where is_active;
     end if;
     if cap in ('identity','pincode','service','support_actions') then
       insert into ride_intelligence.memory(owner_id,audience,slot,preference,source_id)
       select actor_id,'admin','completed',target,chat from ride_intelligence.chat_turns where turn_id=activity.id
       on conflict(owner_id,audience,slot) do update set preference=excluded.preference,source_id=excluded.source_id,changed=clock_timestamp();
     end if;
     result_data:=current_row;
   end if;
   update ride_intelligence.audit set state=case when cap='notification' then 'sending' else 'success' end,result=case when target='get_case' then input else result_data end where id=activity.id;
   return jsonb_build_object('result',result_data,'assistantName',brand->>'name','recipients',recipients,'summarize',target in ('get_ride_summary','get_matching_performance'),'send',coalesce(cap='notification',false));
 exception when others then
   update ride_intelligence.audit set state='failed',result=jsonb_build_object('code',sqlstate,'reason',case when sqlstate='P0001' then sqlerrm else 'Validation failed' end) where id=activity.id;
   return jsonb_build_object('error',case when sqlstate='P0001' then sqlerrm else 'Validation failed. Check the selected data.' end);
 end;
end;
$function$;
CREATE OR REPLACE FUNCTION public.ai_metrics(p_actor uuid, p_turn uuid, p_tool text, p_period text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare output jsonb; salt text; since_at timestamptz;
begin
 select job_token::text into salt from ride_intelligence.settings where
 flags @> '{"master":true,"assistant":true,"operations":true}' for update;
 if not found or not exists(select from public.user_roles r join public.profiles p on p.id=r.user_id
   where p.id=p_actor and p.account_status='active' and r.role='admin') then
   return '{"error":"Operations analysis disabled"}';end if;
 perform from ride_intelligence.audit where actor=p_actor and id=p_turn and tool='ask'
 and state='pending' and created_at>now()-interval '5 minutes' for update;
 if not found then return '{"error":"Request expired"}';end if;
 since_at:=case when p_period='today' then date_trunc('day',now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'
   else now()-interval '24 hours' end;
 if p_tool='get_notification_health' then
   select jsonb_build_object('FCM attempts',sum(attempts),'accepted by FCM',sum(accepted),
    'rejected',sum(rejected),'unconfirmed',sum(attempts-accepted-rejected),
    'scope','Recorded sends only. Device delivery is unverified.') into output
   from ride_intelligence.push_counts where bucket>=since_at;
 else raise exception 'Unsupported analysis';end if;
 update ride_intelligence.audit set tool=p_tool,params=jsonb_build_object('period',p_period),state='success',result=output where id=p_turn;
 return jsonb_build_object('result',output);
end;
$function$
;
-- Existing clients can finish their calls, but AI no longer collects quote amounts.
create or replace function public.note_quote_view(p_pin text,p_vehicle bigint,p_metres integer,p_fare numeric,p_available boolean)
 returns void language plpgsql security definer set search_path='' as $$begin return;end;$$;
alter table ride_intelligence.quote_views enable row level security;
alter table ride_intelligence.push_counts enable row level security;
alter table ride_intelligence.place_limits enable row level security;
revoke all on ride_intelligence.quote_views,ride_intelligence.push_counts,ride_intelligence.place_limits from public,anon,authenticated;
revoke execute on function public.consume_ai_turn from service_role,public,anon,authenticated;
