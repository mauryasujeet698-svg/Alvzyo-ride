-- Builds through 123 load ticket messages directly. They invoke the assistant
-- again only for resolved/in_progress tickets with exclusively [AI] replies.
alter table ride_intelligence.triage
 add column awaiting_agent boolean not null default false,
 add column urgent_alerted boolean not null default false,
 add column pending_message uuid;

-- Keep the existing owner, role, rate, attachment and latest-message checks.
-- An outstanding request for an agent is independent of permission to answer.
create function public.shruti_support(actor_id uuid, op text, args jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 t public.ride_support_tickets%rowtype;
 tr ride_intelligence.triage%rowtype;
 result jsonb;
 mid uuid:=(args->>'message')::uuid;
 urgent boolean:=coalesce(args->>'urgent'='true',false);
 waiting boolean;
 notify boolean;
begin
 if op is null or op not in ('support','reply') then raise exception 'Invalid control'; end if;
 select * into t from public.ride_support_tickets
  where id=(args->>'ticket')::uuid and submitted_by=actor_id for update;
 if not found or t.status not in ('open','in_progress') or t.assigned_to is not null
    or t.admin_responded_at is not null or t.admin_response is not null
    or exists(select from public.ride_support_messages where ticket_id=t.id
               and author_role='admin' and body not like '[AI] %') then return '{}';end if;
 select * into tr from ride_intelligence.triage where ticket=t.id for update;
 if op='support' then
   if tr.disposition='escalated' and tr.awaiting_agent and t.status='in_progress' then
     update ride_intelligence.triage set disposition='resolved' where ticket=t.id;
   end if;
   result:=public.ride_ai_gateway(actor_id,op,args);
   if result->>'id' is null then
     if tr.disposition='escalated' and tr.awaiting_agent then
       update ride_intelligence.triage set disposition='escalated' where ticket=t.id;
     end if;
     return result;
   end if;
   update ride_intelligence.triage set pending_message=mid where ticket=t.id;
   -- The installed form copies the start of the description into the subject.
   if mid is null and t.subject=regexp_replace(left(t.description,100),'\s+',' ','g') then
     result:=result||jsonb_build_object('question',left(t.description,1500));
   end if;
   return result||jsonb_build_object('waiting',coalesce(tr.awaiting_agent,false));
 end if;
 if tr.disposition is distinct from 'pending' or tr.pending_message is distinct from mid then return '{}'; end if;
 waiting:=urgent or args->>'resolved'='false' or
   (tr.awaiting_agent and (args->>'withdraw' is distinct from 'true' or tr.urgent_alerted));
 notify:=(waiting and not tr.awaiting_agent) or (urgent and not tr.urgent_alerted);
 result:=public.ride_ai_gateway(actor_id,'reply',args||jsonb_build_object('resolved',not waiting));
 if result->>'saved'='true' then
   update ride_intelligence.triage set awaiting_agent=waiting,urgent_alerted=urgent or tr.urgent_alerted,
     pending_message=null where ticket=t.id;
   if waiting and args->>'mute' is distinct from 'true' then
     update public.ride_support_tickets set status='in_progress' where id=t.id;
   end if;
   return result||jsonb_build_object('notify',notify);
 end if;
 return result;
end $$;
revoke all on function public.shruti_support from public,anon,authenticated;
grant execute on function public.shruti_support to service_role;

-- Resume only exact single-turn false escalations. Never close a dispute,
-- alter a human reply, send a message, or assume an agent has joined.
with candidates as (
 select t.id from public.ride_support_tickets t join ride_intelligence.triage tr on tr.ticket=t.id
 where tr.disposition='escalated' and t.status='open' and t.priority='normal'
 and t.category='ride' and lower(trim(t.description))='refund' and t.subject=t.description
 and t.attachment_path is null and t.assigned_to is null and t.admin_response is null
 and t.admin_responded_at is null and t.admin_unread
 and (select count(*) from public.ride_support_messages where ticket_id=t.id)=1
 and exists(select from public.ride_support_messages where ticket_id=t.id and author_role='admin'
  and body like '[AI] % · Use the authorized app screen or official support for this request.')
 for update of t
), resumed as (
 update public.ride_support_tickets set status='in_progress',admin_unread=false,updated_at=now()
 where id in(select id from candidates) returning id
)
update ride_intelligence.triage set disposition='resolved' where ticket in(select id from resumed);
