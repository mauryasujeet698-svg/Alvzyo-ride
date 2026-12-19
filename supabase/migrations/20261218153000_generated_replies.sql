-- Keep generated text verbatim, including short greetings.
do $patch$
declare
  src text := pg_get_functiondef('public.ride_ai_gateway(uuid,text,jsonb)'::regprocedure);
  old_expr text := $body$case when args->>'answer'='How can I help?' then brand->>t.app_role else left(args->>'answer',900) end$body$;
begin
  if position(old_expr in src)=0 then raise exception 'Unexpected gateway revision'; end if;
  src := replace(src,old_expr,$body$left(args->>'answer',900)$body$);
  execute src;
end $patch$;
