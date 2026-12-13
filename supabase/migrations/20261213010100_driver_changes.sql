create table public.driver_change_requests (
 id uuid primary key default gen_random_uuid(),
 driver_id uuid not null references public.driver_profiles(user_id) on delete cascade,
 original jsonb not null, proposed jsonb not null,
 status text not null default 'pending' check(status in ('pending','approved','rejected')),
 created_at timestamptz not null default now(), reviewed_at timestamptz, reviewed_by uuid
);
create unique index driver_one_change on public.driver_change_requests(driver_id) where status='pending';
create index driver_change_history on public.driver_change_requests(driver_id,created_at desc);
alter table public.driver_change_requests enable row level security;
revoke all on public.driver_change_requests from public,anon,authenticated;
grant select on public.driver_change_requests to authenticated,service_role;
create policy own_change_history on public.driver_change_requests for select to authenticated
 using(driver_id=(select auth.uid()));

create function dispatch_private.driver_fields(p_driver uuid)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('full_name',p.full_name,'vehicle_registration',d.vehicle_registration,
   'vehicle_make',d.vehicle_make,'vehicle_model',d.vehicle_model,'vehicle_color',d.vehicle_color)
 from public.driver_profiles d join public.profiles p on p.id=d.user_id where d.user_id=p_driver;
$$;
revoke all on function dispatch_private.driver_fields from public,anon,authenticated;

create function public.request_driver_change(p_fields jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); old_fields jsonb; changes jsonb:='{}'; field text; val text; result uuid;
begin
 perform 1 from public.driver_profiles d join public.profiles p on p.id=d.user_id
 where d.user_id=uid and p.account_status='active' and d.verification_status='approved' for update;
 if not found then raise exception 'Approved driver required'; end if;
 old_fields:=dispatch_private.driver_fields(uid);
 for field in select jsonb_object_keys(p_fields) loop
   val:=btrim(p_fields->>field);
   if not old_fields ? field or jsonb_typeof(p_fields->field)<>'string' or length(val) not between 1 and 80
     or val ~ '[[:cntrl:]]' then raise exception 'Invalid field'; end if;
   if field='vehicle_registration' then
     val:=upper(regexp_replace(val,'[ -]','','g'));
     if val !~ '^[A-Z0-9]{6,15}$' then raise exception 'Invalid vehicle registration'; end if;
   end if;
   if val is distinct from old_fields->>field then changes:=changes||jsonb_build_object(field,val); end if;
 end loop;
 if changes='{}' then raise exception 'Enter a change'; end if;
 insert into public.driver_change_requests(driver_id,original,proposed) values(uid,old_fields,changes) returning id into result;
 return result;
end;
$$;
revoke all on function public.request_driver_change from public,anon;
grant execute on function public.request_driver_change to authenticated;

create function public.review_driver_change(p_admin uuid,p_request uuid,p_decision text) returns void
language plpgsql security definer set search_path='' as $$
declare item public.driver_change_requests%rowtype; data jsonb;
begin
 if p_decision is null or p_decision not in ('approved','rejected') or not exists(
  select 1 from public.user_roles r join public.profiles p on p.id=r.user_id
  where r.user_id=p_admin and r.role::text='admin' and p.account_status='active'
 ) then raise exception 'Invalid review'; end if;
 select * into item from public.driver_change_requests where id=p_request and status='pending' for update;
 if not found or item.driver_id=p_admin then raise exception 'Review unavailable'; end if;
 if p_decision='approved' then
   perform 1 from public.driver_profiles d join public.profiles p on p.id=d.user_id
     where d.user_id=item.driver_id and d.verification_status='approved' and p.account_status='active'
       and d.availability_status='offline' for update;
   if not found or dispatch_private.driver_fields(item.driver_id) is distinct from item.original then
     raise exception 'Driver must be offline with unchanged approved details';
   end if;
   data:=item.original||item.proposed;
   if item.proposed ? 'full_name' then
     update public.profiles set full_name=data->>'full_name' where id=item.driver_id;
   end if;
   update public.driver_profiles set vehicle_registration=data->>'vehicle_registration',
     vehicle_make=data->>'vehicle_make',vehicle_model=data->>'vehicle_model',vehicle_color=data->>'vehicle_color'
     where user_id=item.driver_id;
 end if;
 update public.driver_change_requests set status=p_decision,reviewed_at=now(),reviewed_by=p_admin where id=item.id;
end;
$$;
revoke all on function public.review_driver_change from public,anon,authenticated;
grant execute on function public.review_driver_change to service_role;

-- An approved account cannot bypass review through a direct profile update.
create function dispatch_private.guard_identity() returns trigger
language plpgsql set search_path='' as $$
begin
 if current_user='authenticated' and exists(select 1 from public.driver_profiles
    where user_id=old.id and verification_status in ('approved','suspended')) then
   raise exception 'Submit identity changes for review';
 end if;
 return new;
end;
$$;
revoke all on function dispatch_private.guard_identity from public,anon,authenticated;
create trigger driver_identity_review before update of full_name,phone_e164 on public.profiles
 for each row when(old.full_name is distinct from new.full_name or old.phone_e164 is distinct from new.phone_e164)
 execute function dispatch_private.guard_identity();
