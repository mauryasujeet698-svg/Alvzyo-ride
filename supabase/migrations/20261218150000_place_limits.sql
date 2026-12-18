create table if not exists ride_intelligence.place_limits(
 actor uuid primary key, day date not null, hits integer not null
);
revoke all on ride_intelligence.place_limits from public,anon,authenticated;
create or replace function public.reserve_place_search(p_actor uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare d date := (now() at time zone 'Asia/Kolkata')::date; a uuid;
begin
 if not exists(select 1 from public.profiles where id=p_actor and account_status='active') then return false; end if;
 foreach a in array array[p_actor,'00000000-0000-0000-0000-000000000000'::uuid] loop
  insert into ride_intelligence.place_limits as l values(a,d,1)
  on conflict(actor) do update set day=d,hits=case when l.day=d then l.hits+1 else 1 end
    where l.day<>d or l.hits<case when a=p_actor then 40 else 250 end;
  if not found then raise exception 'Search limit' using errcode='P0001'; end if;
 end loop;
 return true;
exception when raise_exception then return false;
end $$;
revoke all on function public.reserve_place_search(uuid) from public,anon,authenticated;
grant execute on function public.reserve_place_search(uuid) to service_role;
