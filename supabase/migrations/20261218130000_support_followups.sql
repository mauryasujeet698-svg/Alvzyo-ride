-- Only the last owner message can start a new turn. Keep the existing
-- ownership, assignment, admin reply, quota and pending-turn guards.
do $patch$
declare
  src text := pg_get_functiondef('public.ride_ai_gateway(uuid,text,jsonb)'::regprocedure);
begin
  src := replace(src, 't.created_at<now()-interval ''10 minutes''',
    'coalesce(t.updated_at,t.created_at)<now()-interval ''10 minutes''');
  src := replace(src,'(select count(*) from public.ride_support_messages where ticket_id=t.id)<>2',
    $body$(args->>'message')::uuid is distinct from
      (select id from public.ride_support_messages where ticket_id=t.id order by created_at desc,id desc limit 1)$body$);
  src := replace(src,'and body like ''[AI] %'';', 'and body like ''[AI] %'' order by created_at desc,id desc limit 1;');
  src := replace(src,'''length'',length(coalesce(followup,t.description))',
    $body$'ownerHistory',case when followup is not null then
       jsonb_build_array(t.subject||' '||t.description) ||
         coalesce((select jsonb_agg(body) from public.ride_support_messages
           where ticket_id=t.id and author_role='owner' and id<>(args->>'message')::uuid),'[]'::jsonb) end,
     'length',length(coalesce(followup,t.description))$body$);
  if position('ownerHistory' in src)=0 or position('order by created_at desc,id desc limit 1' in src)=0
     or position('ticket_id=t.id)<>2' in src)>0 then raise exception 'Unexpected support gateway revision'; end if;
  execute src;
end $patch$;
