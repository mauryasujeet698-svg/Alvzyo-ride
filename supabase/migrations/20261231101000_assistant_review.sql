-- The same verified rules power full-day and rolling reports.
do $$
declare src text:=pg_get_functiondef('ride_intelligence.signals()'::regprocedure);
 g text:=pg_get_functiondef('public.ride_ai_gateway(uuid,text,jsonb)'::regprocedure);
begin
 src:=replace(src,'ride_intelligence.signals()','ride_intelligence.signals_since(start_at timestamptz)');
 src:=replace(src,'now()-interval ''24 hours''','start_at');
 src:=replace(src,'''window_hours'',24','''since'',start_at');
 if src not like '%signals_since%' or src like '%interval ''24 hours''%' then raise exception 'Signal definition changed'; end if;
 execute src;
 g:=replace(g,'result_data:=ride_intelligence.signals();',$report$
 if input->>'period'='today' then
  result_data:=ride_intelligence.signals_since(date_trunc('day',now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata')||'{"today":true}'::jsonb;
 else result_data:=ride_intelligence.signals();end if;$report$);
 if g not like '%signals_since%' then raise exception 'Assistant gateway changed';end if;
 execute g;
end $$;
revoke all on function ride_intelligence.signals_since from public,anon,authenticated;
-- Only a specific AI reply owned by the requesting user can be shared.
alter table ride_intelligence.dialog_messages add column reported_at timestamptz;
create function public.report_assistant_reply(p_actor uuid,p_role text,p_dialog uuid,p_seq bigint)
returns bool language plpgsql security definer set search_path='' as $$
declare msg text;
begin
 if p_role not in ('customer','driver') or not exists(select from public.profiles p join public.user_roles u on u.user_id=p.id
 where p.id=p_actor and p.account_status='active' and u.role::text=p_role) then return false;end if;
 perform pg_advisory_xact_lock(hashtext(p_actor::text));
 select m.body into msg from ride_intelligence.dialog_messages m join ride_intelligence.dialogs d on d.id=m.dialog
 where d.owner_id=p_actor and d.audience=p_role and d.id=p_dialog and m.seq=p_seq and m.speaker='ai' for update of m;
 if not found then return false; end if;
 update ride_intelligence.dialog_messages set reported_at=now() where seq=p_seq and reported_at is null;
 if not found then return true;end if;
 if (select count(*) from public.ride_support_tickets where submitted_by=p_actor and subject='Reported AI reply' and created_at>now()-interval '1 hour')>=10 then raise exception 'Report limit';end if;
 insert into public.ride_support_tickets(submitted_by,app_role,category,subject,description,status,priority,created_at)
 values(p_actor,p_role,'technical','Reported AI reply','Reported response · '||msg,'open','normal',now());
 return true;
end $$;
revoke all on function public.report_assistant_reply from public,anon,authenticated;
grant execute on function public.report_assistant_reply to service_role;
