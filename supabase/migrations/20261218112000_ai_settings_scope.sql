-- Scope every settings write to the singleton under PostgREST safeupdate.
do $patch$
declare
  original text := pg_get_functiondef('public.ride_ai_gateway(uuid,text,jsonb)'::regprocedure);
  patched text;
begin
  patched := regexp_replace(original,
    '(update ride_intelligence[.]settings set [^;]+);', '\1 where singleton is true;', 'gi');
  if regexp_count(patched, 'where singleton is true;', 1, 'i') <> 3 then
    raise exception 'Unexpected gateway revision';
  end if;
  execute patched;
end $patch$;

