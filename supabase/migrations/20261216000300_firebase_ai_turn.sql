-- The client supplies an untrusted classification. Recover the original command
-- from the server and consume the turn once, even for concurrent replies.
create function public.consume_ai_turn(p_actor uuid,p_id uuid,p_kind text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare item ride_intelligence.audit%rowtype; t public.ride_support_tickets%rowtype;
begin
 update ride_intelligence.audit set params=params||'{"consumed":true}'::jsonb
 where id=p_id and actor=p_actor and tool=p_kind and p_kind in ('ask','support')
 and state='pending' and not params?'consumed' and created_at>now()-interval '5 minutes'
 returning * into item;
 if not found then return '{}';end if;
 if p_kind='ask' then return jsonb_build_object('id',item.id,'request',item.request);end if;
 select * into t from public.ride_support_tickets where id=item.request::uuid and submitted_by=p_actor
   and status='open' and assigned_to is null and admin_responded_at is null;
 if not found then return '{}';end if;
 return jsonb_build_object('id',item.id,'ticket',t.id,'category',t.category,'role',t.app_role,
   'question',left(t.subject||' '||t.description,1500),'length',length(t.description),
   'attachment',t.attachment_path is not null);
end;
$$;
revoke all on function public.consume_ai_turn from public,anon,authenticated;
grant execute on function public.consume_ai_turn to service_role;
