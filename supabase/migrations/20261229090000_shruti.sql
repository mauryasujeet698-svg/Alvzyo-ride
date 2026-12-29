-- Private conversations. Only an explicit request can authorize a support agent.
create table ride_intelligence.dialogs(
 id uuid primary key default gen_random_uuid(), owner_id uuid not null, audience text not null check(audience in ('driver','customer')),
 phase text not null default 'AI_ACTIVE' check(phase in ('AI_ACTIVE','WAITING_FOR_HUMAN','HUMAN_ACTIVE','RESOLVED')),
 agent uuid, lease timestamptz, muted boolean not null default false,
 priority int not null default 0, concern text, alerted timestamptz, pending uuid,
 changed timestamptz not null default now(), check((agent is not null)=(phase='HUMAN_ACTIVE')));
create index dialog_owner on ride_intelligence.dialogs(owner_id,audience,changed desc);
create index dialog_queue on ride_intelligence.dialogs(priority desc,changed desc) where priority>0;
create table ride_intelligence.dialog_messages(
 seq bigint generated always as identity primary key, dialog uuid references ride_intelligence.dialogs on delete cascade,
 speaker text not null, body text not null check(length(body) between 1 and 900),
 sent timestamptz not null default now(),nonce uuid, unique(dialog,nonce));
create index dialog_tail on ride_intelligence.dialog_messages(dialog,seq desc);
alter table ride_intelligence.dialogs enable row level security;
alter table ride_intelligence.dialog_messages enable row level security;
revoke all on ride_intelligence.dialogs,ride_intelligence.dialog_messages from public,anon,authenticated;
-- Extend the existing role-scoped memory and personal reads without requiring a ticket.
do $$
declare src text:=pg_get_functiondef('public.ride_ai_gateway(uuid,text,jsonb)'::regprocedure);
begin
 src:=replace(src,'then raise exception ''Case required'';', $patch$and not exists(
 select from ride_intelligence.dialogs where owner_id=actor_id and audience=cap and id=(args->>'source')::uuid
 ) then raise exception 'Case required';$patch$);
 if position('ride_intelligence.dialogs' in src)=0 then raise exception 'Gateway version mismatch';end if;
 execute src;
end $$;

create function public.shruti_dialog(actor_id uuid, op text, args jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 r text:=args->>'role'; d ride_intelligence.dialogs%rowtype; cfg ride_intelligence.settings%rowtype;
 msg text:=trim(args->>'text'); n uuid:=(args->>'nonce')::uuid; event text;
 outbox boolean:=false; rank_no int:=0; generate boolean:=false; data jsonb;
begin
 if r is null or r not in ('customer','driver','admin') or not exists(
 select from public.profiles p join public.user_roles u on u.user_id=p.id where p.id=actor_id and p.account_status='active' and u.role::text=r
 ) then raise exception 'Invalid identity';end if;
 select * into cfg from ride_intelligence.settings where singleton;
 if r='admin' and op='queue' then
  with expired as (update ride_intelligence.dialogs set phase='WAITING_FOR_HUMAN',agent=null,lease=null,pending=null,changed=now() where phase='HUMAN_ACTIVE' and lease<=now() returning id)
  insert into ride_intelligence.dialog_messages(dialog,speaker,body) select id,'system','Agent disconnected. Your request remains open.' from expired;
  return jsonb_build_object('items',coalesce((select jsonb_agg(to_jsonb(x)) from (
    select id,audience,phase,priority,concern,changed,agent=actor_id as mine from ride_intelligence.dialogs
     where priority>0 order by priority desc, changed desc limit 40 offset least(1000,greatest(0,(args->>'offset')::int))
   ) x),'[]'));
 end if;
 if op in ('send','reply','accept','resolve','review','new') then
   perform pg_advisory_xact_lock(hashtext(actor_id::text));
   if (select count(*) from ride_intelligence.audit where actor=actor_id and tool='dialog' and params->>'role'=r and created_at>now()-interval '1 minute')>=20 then
    return '{"error":"Too many messages. Please try again in a minute."}';end if;
 end if;
 if args->>'dialog' is null and r<>'admin' and op in ('read','new') then
   select * into d from ride_intelligence.dialogs where owner_id=actor_id and audience=r order by changed desc limit 1 for update;
   if d.id is null or (op='new' and d.phase in ('AI_ACTIVE','RESOLVED') and exists(select from ride_intelligence.dialog_messages where dialog=d.id)) then
    insert into ride_intelligence.dialogs(owner_id,audience) values(actor_id,r) returning * into d;
   end if;
 else
   select * into d from ride_intelligence.dialogs where id=(args->>'dialog')::uuid and
    ((r<>'admin' and owner_id=actor_id and audience=r) or (r='admin' and priority>0)) for update;
 end if;
 if d.id is null then raise exception 'Invalid identity';end if;
 if d.phase='HUMAN_ACTIVE' and (d.lease<=now() or not exists(
 select from public.profiles p join public.user_roles u on u.user_id=p.id where p.id=d.agent and p.account_status='active' and u.role='admin')) then
   d.agent:=null; d.lease:=null; d.phase:='WAITING_FOR_HUMAN';d.pending:=null;
   event:='The agent disconnected. Your request is still open.';
   if r='admin' then op:='expired'; end if;
 end if;
 if r='admin' then
   if op='accept' and d.phase='WAITING_FOR_HUMAN' and cfg.flags->>'support_actions'='true' then
     d.agent:=actor_id; d.phase:='HUMAN_ACTIVE'; d.pending:=null; event:='A support agent joined.';
   elsif op='review' and d.phase in ('AI_ACTIVE','RESOLVED') then
     d.priority:=0;d.concern:=null;
   elsif op<>'expired' then
     if d.agent is distinct from actor_id or op not in ('reply','resolve','read') then return '{"error":"This chat is not assigned to you."}'; end if;
     if op='resolve' then
       d.phase:='RESOLVED'; d.agent:=null; d.lease:=null; d.muted:=false; d.priority:=0;d.concern:=null;
       event:='The support session ended. AI assistance is available again.';
     elsif op='reply' then
       if n is null or cfg.flags->>'support_actions' is distinct from 'true' then raise exception 'Invalid control';end if;
       insert into ride_intelligence.dialog_messages(dialog,speaker,body,nonce) values(d.id,'support',msg,n) on conflict do nothing;
     end if;
   end if;
   if d.agent=actor_id and (d.lease is null or d.lease<now()+interval '90 seconds') then d.lease:=now()+interval '2 minutes';end if;
 elsif op='send' then
   if n is null or length(msg)>600 then raise exception 'Invalid control';end if;
   insert into ride_intelligence.dialog_messages(dialog,speaker,body,nonce) values(d.id,'user',msg,n) on conflict do nothing;
   if found then
    if d.phase='RESOLVED' then d.phase:='AI_ACTIVE';end if;
    if args->>'request'='true' and d.phase='AI_ACTIVE' then
      d.phase:='WAITING_FOR_HUMAN'; event:='Human assistance requested.';rank_no:=2;
    end if;
    if args->>'withdraw'='true' and d.phase='WAITING_FOR_HUMAN' then
      d.phase:='AI_ACTIVE';d.muted:=false;event:='Human assistance request withdrawn.';
      if d.concern='human' then d.priority:=0;d.concern:=null;end if;
    end if;
    if d.phase='WAITING_FOR_HUMAN' and args ? 'mute' then d.muted:=(args->>'mute')::boolean;end if;
    if args->>'urgent'='true' then rank_no:=3;end if;
    generate:=d.agent is null and not d.muted and cfg.flags->>'master'='true' and cfg.flags->>r='true';
    if generate and rank_no=0 and ((select count(*) from ride_intelligence.audit where actor=actor_id and tool='dialog' and params->>'role'=r and created_at>now()-interval '1 hour')>=(cfg.limits->>r)::int
       or (select count(*) from ride_intelligence.audit where created_at>now()-interval '24 hours')>=(cfg.limits->>'daily')::int) then
       raise exception 'AI limit reached';end if;
    d.pending:=case when generate then n end;
    if not generate and d.agent is null and not d.muted then event:=concat_ws(' ',event,'AI assistance is currently off.');end if;
   else op:='read';end if;
 elsif op='finish' then
   if d.pending=n and d.agent is null and not d.muted then
     d.pending:=null;
     insert into ride_intelligence.dialog_messages(dialog,speaker,body) values(d.id,'ai',msg);
     if args->>'concern' in ('technical','service','safety','security') then
       rank_no:=case when args->>'concern' in ('safety','security') then 3 else 1 end;
     end if;
   end if;
 elsif op not in ('read','new') then raise exception 'Invalid control';
 end if;
 if rank_no>0 and rank_no>=d.priority then
   d.concern:=case when rank_no=2 then 'human' else args->>'concern' end;
   outbox:=rank_no>=2 and (rank_no>d.priority or d.alerted is null or d.alerted<now()-interval '30 minutes')
     and not exists(select from ride_intelligence.dialogs where owner_id=d.owner_id and audience=d.audience and alerted>now()-interval '10 minutes' and priority>=rank_no);
   if outbox then d.alerted:=now();end if;
   d.priority:=rank_no;
 end if;
 if event is not null then insert into ride_intelligence.dialog_messages(dialog,speaker,body) values(d.id,'system',event);end if;
 if op not in ('read','finish') or event is not null then
   insert into ride_intelligence.audit(actor,tool,state,params) values(actor_id,'dialog','success',jsonb_build_object('role',r,'event',op,'dialog',d.id,'priority',d.priority));
 end if;
 if op<>'read' or event is not null then d.changed:=clock_timestamp();end if;
 update ride_intelligence.dialogs set phase=d.phase,agent=d.agent,lease=d.lease,muted=d.muted,priority=d.priority,concern=d.concern,alerted=d.alerted,pending=d.pending,changed=d.changed
   where id=d.id and (changed<>d.changed or lease is distinct from d.lease);
 if r='admin' and d.agent is distinct from actor_id then return jsonb_build_object('phase',d.phase);end if;
 select jsonb_agg(to_jsonb(x) order by seq) into data from (
  select seq,speaker,body,sent from ride_intelligence.dialog_messages where dialog=d.id and seq<coalesce((args->>'before')::bigint,9223372036854775807)
  order by seq desc limit 40)x;
 return jsonb_build_object('dialog',d.id,'phase',d.phase,'muted',d.muted,'messages',coalesce(data,'[]'),
  'notify',outbox,'generate',generate,'branding',cfg.branding,'urgent',rank_no=3);
end $$;
revoke all on function public.shruti_dialog from public,anon,authenticated;
grant execute on function public.shruti_dialog to service_role;

create table ride_intelligence.area_orders(
 id uuid primary key, actor uuid not null, chat uuid not null, last_turn uuid not null,
 pin text not null, enabled bool not null, hours int check(hours between 1 and 2160),
 original bool not null, revision text not null, created timestamptz default now(),
 status text default 'pending', started timestamptz, ends timestamptz);
alter table ride_intelligence.area_orders enable row level security;
revoke all on ride_intelligence.area_orders from public,anon,authenticated;
create index orders_chat on ride_intelligence.area_orders(actor,chat,created desc);
create unique index orders_active on ride_intelligence.area_orders(pin) where status='active';

create function ride_intelligence.restore_orders() returns void language plpgsql security definer set search_path='' as $$
declare o ride_intelligence.area_orders%rowtype; restored bool;
begin
 update ride_intelligence.area_orders set status='expired' where status='pending' and created<=now()-interval '5 minutes';
 for o in select * from ride_intelligence.area_orders where status='active' and ends<=now() order by ends limit 100 for update skip locked loop
  begin
   update public.service_area_pincodes set is_active=o.original where pincode=o.pin and archived_at is null and xmin::text=o.revision and is_active=o.enabled returning is_active into restored;
   if found and restored is distinct from o.original then raise exception 'Restore failed';end if;
   update ride_intelligence.area_orders set status=case when restored=o.original then 'restored' else 'manual change preserved' end where id=o.id;
  exception when others then
   update ride_intelligence.area_orders set status='failed' where id=o.id;
  end;
 end loop;
end $$;
revoke all on function ride_intelligence.restore_orders from public,anon,authenticated;
select cron.schedule('shruti-restore','* * * * *','select ride_intelligence.restore_orders()');

create function public.shruti_area(actor_id uuid,op text,args jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare
 a ride_intelligence.audit%rowtype; o ride_intelligence.area_orders%rowtype;
 cid uuid; prev uuid; answer text; pin_code text:=args->>'pin'; current_value bool; rev text;
begin
 perform pg_advisory_xact_lock(hashtext(actor_id::text));
 if not exists(select from public.user_roles u join public.profiles p on p.id=u.user_id where p.id=actor_id and p.account_status='active' and u.role='admin') then raise exception 'Administrator required';end if;
 select * into a from ride_intelligence.audit where actor=actor_id and id=(args->>'id')::uuid and state='pending' and tool='ask' and created_at>now()-interval '5 minutes' for update;
 select chat into cid from ride_intelligence.chat_turns where turn_id=a.id;
 if cid is null or a.id<>(select turn_id from ride_intelligence.chat_turns where chat=cid order by seq desc limit 1) then raise exception 'Invalid control';end if;
 select turn_id into prev from ride_intelligence.chat_turns where chat=cid order by seq desc offset 1 limit 1;
 select * into o from ride_intelligence.area_orders where actor=actor_id and chat=cid order by created desc limit 1 for update;
 if not exists(select from ride_intelligence.settings where flags @> '{"master":true,"assistant":true,"service":true}' for share) then
 answer:='Service management is off in AI Controls.';
 elsif op='status' then
 select string_agg(line,E'\n') into answer from (select pin||case when enabled then ' · enable' else ' · disable' end||' · '||status||
 coalesce(' · end '||to_char(ends at time zone 'Asia/Kolkata','DD Mon YYYY HH24:MI')||' IST','') as line
 from ride_intelligence.area_orders where actor=actor_id and (pin_code is null or pin=pin_code) and (chat=cid or args->>'all'='true' or pin_code is not null)
 order by created desc limit 10) x;
 answer:=coalesce(answer,'No recorded pincode changes here.');
 elsif op='preview' or (op='edit' and o.last_turn=prev and o.status='pending' and o.created>now()-interval '5 minutes') then
 pin_code:=coalesce(pin_code,o.pin);
 select is_active,xmin::text into current_value,rev from public.service_area_pincodes where pincode=pin_code and archived_at is null;
 if not found then answer:='Pincode unavailable.';
 elsif exists(select from ride_intelligence.area_orders where pin=pin_code and status='active') then answer:='A temporary change is already active here.';
 else
 update ride_intelligence.area_orders set status='replaced' where actor=actor_id and chat=cid and status='pending';
 insert into ride_intelligence.area_orders(id,actor,chat,last_turn,pin,enabled,hours,original,revision)
 values(a.id,actor_id,cid,a.id,pin_code,coalesce((args->>'enabled')::bool,o.enabled),coalesce((args->>'hours')::int,case when op='edit' then o.hours end),current_value,rev) returning * into o;
 answer:=case when o.enabled then 'Enable' else 'Disable' end||' new bookings in '||o.pin||' across all categories'||coalesce(' for '||o.hours||' hours','')||'? Reply Yes within five minutes.';
 end if;
 elsif op='confirm' and o.last_turn=prev and o.status='pending' and o.created>now()-interval '5 minutes' then
 begin
 update public.service_area_pincodes set is_active=o.enabled where pincode=o.pin and archived_at is null and xmin::text=o.revision and is_active=o.original returning is_active,xmin::text into current_value,rev;
 if current_value is distinct from o.enabled then raise exception 'Changed';end if;
 update ride_intelligence.area_orders set started=now(),ends=now()+hours*interval '1 hour',revision=rev,status=case when hours is null then 'completed' else 'active' end where id=o.id returning * into o;
 answer:=o.pin||case when o.enabled then ' enabled' else ' disabled' end||coalesce(' until '||to_char(o.ends at time zone 'Asia/Kolkata','DD Mon YYYY HH24:MI')||' IST','')||'. Existing rides are unaffected.';
 exception when others then
 update ride_intelligence.area_orders set status='failed' where id=o.id;
 answer:='Could not verify the change. Request a fresh preview.';
 end;
 else answer:='No current pincode preview in this chat. Nothing changed.';
 end if;
 update ride_intelligence.audit set tool='area_order',result=to_jsonb(answer),state='success' where id=a.id;
 return jsonb_build_object('result',answer);
end $$;
revoke all on function public.shruti_area from public,anon,authenticated;
grant execute on function public.shruti_area to service_role;
