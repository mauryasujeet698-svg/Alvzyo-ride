do $$
declare d text;
begin
 d:=pg_get_functiondef('public.get_ride_quote_context(text,bigint,double precision,double precision)'::regprocedure);
 if position('if v_pincode.boundary is null then' in d)=0 then raise exception 'Unexpected quote definition'; end if;
 d:=replace(d, '  if v_pincode.boundary is null then
    raise exception ''Pickup boundary has not been configured for this pincode'' using errcode=''P0001'';
  end if;', '');
 d:=replace(d,'if not extensions.st_covers(', 'if v_pincode.boundary is not null and not extensions.st_covers(');
 execute d;
end $$;