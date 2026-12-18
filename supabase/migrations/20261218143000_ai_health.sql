-- Authenticate fixed synthetic checks with the existing private scheduler token.
create or replace function public.ride_ai_probe_allowed(p_token text)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from ride_intelligence.settings where singleton is true
    and job_token::text=p_token and flags @> '{"master":true}');
$$;
revoke all on function public.ride_ai_probe_allowed(text) from public,anon,authenticated;
grant execute on function public.ride_ai_probe_allowed(text) to service_role;
