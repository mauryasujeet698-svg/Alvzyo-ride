-- Conversation membership is private and separate from immutable action history.
create table ride_intelligence.chats(
 id uuid primary key, owner_id uuid not null, title text not null check(length(title) between 1 and 80),
 changed timestamptz not null default clock_timestamp());
create index chats_recent on ride_intelligence.chats(owner_id,changed desc,id);
create table ride_intelligence.chat_turns(
 chat uuid references ride_intelligence.chats on delete cascade, turn_id uuid primary key,
 nonce uuid not null, seq bigint generated always as identity,unique(chat,nonce));
create index chat_sequence on ride_intelligence.chat_turns(chat,seq desc);
revoke all on ride_intelligence.chats,ride_intelligence.chat_turns from public,anon,authenticated;

do $patch$
declare src text:=pg_get_functiondef('public.ride_ai_gateway(uuid,text,jsonb)'::regprocedure);
begin
src:=replace(src,'recipients uuid[];', 'cid uuid; memory jsonb; recipients uuid[];');
src:=replace(src,$a$elsif op='branding' then$a$,$b$
 elsif op='history' then
   cid:=(args->>'chat')::uuid;
   if args->>'mode'='list' then
     return jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(q)) from (
      select c.id,c.title,c.changed,(select left(a.request,100) from ride_intelligence.chat_turns m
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
     update ride_intelligence.chats set title=left(trim(args->>'title'),80) where id=cid;
   elsif args->>'mode'='delete' then
     update ride_intelligence.audit set state='expired' where actor=actor_id and state in ('pending','proposed')
       and id in(select turn_id from ride_intelligence.chat_turns where chat=cid);
     delete from ride_intelligence.chats where id=cid;
   elsif args->>'mode'='open' then
     return jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(q)) from (
       select a.request,a.state,a.created_at,a.result,a.tool from ride_intelligence.chat_turns m join ride_intelligence.audit a on a.id=m.turn_id
       where m.chat=cid and a.actor=actor_id order by m.seq desc limit 40 offset greatest(0,coalesce((args->>'offset')::int,0))) q),'[]'::jsonb));
   else return '{"error":"Unknown chat operation"}';end if;
   return '{"saved":true}';
 elsif op='branding' then$b$);
src:=replace(src,$a$'admin','voice','tone'$a$,$b$'admin','voice','tone','description','reportStyle'$b$);
src:=replace(src,$a$if op='ask' then return jsonb_build_object('id',activity.id,'branding',brand);end if;$a$,$b$
 if op='ask' then
   cid:=(args->>'chat')::uuid;
   if cid is not null then
     if (args->>'nonce') is null then raise exception 'Missing turn identifier'; end if;
     insert into ride_intelligence.chats(id,owner_id,title) values(cid,actor_id,left(trim(activity.request),80)) on conflict do nothing;
     update ride_intelligence.chats set changed=clock_timestamp() where id=cid and owner_id=actor_id;
     if not found then raise exception 'Administrator required';end if;
     select jsonb_agg(to_jsonb(q) order by q.seq) into memory from (
       select m.seq,a.request,a.tool,a.state,case when a.tool='conversation' then left(a.result#>>'{}',240) end as reply
       from ride_intelligence.chat_turns m join ride_intelligence.audit a on a.id=m.turn_id
       where m.chat=cid and a.actor=actor_id order by m.seq desc limit 5) q;
     update ride_intelligence.audit set state='expired' where actor=actor_id and state in ('pending','proposed')
       and id in(select turn_id from ride_intelligence.chat_turns where chat=cid);
     insert into ride_intelligence.chat_turns(chat,turn_id,nonce)values(cid,activity.id,(args->>'nonce')::uuid);
   end if;
   return jsonb_build_object('id',activity.id,'branding',brand,'memory',memory,'categories',
     (select jsonb_agg(code order by code) from public.vehicle_categories where is_active));
 end if;$b$);
src:=replace(src,$a$target:=activity.tool;input:=activity.params;$a$,$b$
   if exists(select 1 from ride_intelligence.chat_turns where turn_id=activity.id and chat is distinct from (args->>'chat')::uuid)
   then return '{"error":"Confirmation belongs to another conversation"}'; end if;
   target:=activity.tool;input:=activity.params;$b$);
src:=replace(src,$a$then return '{"error":"AI limit reached"}';end if;$a$,$b$then
    if op='support' then
      return jsonb_build_object('error','AI limit reached','retryMinutes',case
        when (select count(*) from ride_intelligence.audit where created_at>now()-interval '24 hours')>=500 then 1440
        else greatest(1,(select ceil(extract(epoch from min(created_at)+interval '1 hour'-now())/60)::integer
          from ride_intelligence.audit where actor=actor_id and created_at>now()-interval '1 hour')) end);
    end if;
    return '{"error":"AI limit reached"}';end if;$b$);
src:=replace(src,$a$'confirmed_changes',count(*)$a$,$b$'support_escalations',(select count(*) from ride_intelligence.audit where tool='support' and state='escalated' and created_at>=now()-interval '24 hours'),
 'push_rejections_24h',(select coalesce(sum(rejected),0) from ride_intelligence.push_counts where bucket>now()-interval '24 hours'),
 'unconfirmed_pushes_24h',(select coalesce(sum(attempts-accepted-rejected),0) from ride_intelligence.push_counts where bucket>now()-interval '24 hours'),
 'negative_final_fares_24h',(select count(*) from public.rides where created_at>=now()-interval '24 hours' and final_fare<0),
 'matches_over_2m_24h',(select count(*) from public.rides where created_at>=now()-interval '24 hours' and accepted_at>created_at+interval '2 minutes'),
 'cancelled_rides_24h',(select count(*) from public.rides where created_at>=now()-interval '24 hours' and status='cancelled'),
 'failed_searches_24h',(select count(*) from public.rides where created_at>=now()-interval '24 hours' and status='no_driver_found'),
 'confirmed_changes',count(*)$b$);
src:=replace(src,$a$where p.is_active group by p.pincode$a$,$b$where p.is_active and (nullif(input->>'locality','') is null or p.pincode=input->>'locality' or exists(
   select 1 from public.service_areas sa where sa.id=p.service_area_id and sa.is_active
    and lower(input->>'locality') in (lower(sa.city),lower(sa.name)))) group by p.pincode$b$);
if position('retryMinutes' in src)=0 or position('Confirmation belongs' in src)=0 or position('Missing turn identifier' in src)=0 or position('Unknown chat operation' in src)=0 then raise exception 'Gateway revision mismatch';end if;
execute src;
end $patch$;
