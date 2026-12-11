alter table public.ride_support_tickets
  add column app_role text check (app_role in ('customer','driver')),
  add column attachment_path text,
  add column admin_unread boolean not null default true;
update public.ride_support_tickets t set app_role=case
  when exists(select 1 from public.rides r where r.id=t.ride_id and r.driver_id=t.submitted_by) then 'driver'
  when exists(select 1 from public.rides r where r.id=t.ride_id and r.customer_id=t.submitted_by) then 'customer'
  when exists(select 1 from public.user_roles ur where ur.user_id=t.submitted_by and ur.role='driver') then 'driver'
  else 'customer' end;

create table public.ride_support_messages (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.ride_support_tickets(id) on delete cascade,
  author_role text not null check (author_role in ('owner','admin')),
  body text not null check (length(btrim(body)) between 2 and 4000),
  created_at timestamptz not null default now()
);
create index ride_support_messages_ticket_idx on public.ride_support_messages(ticket_id,created_at,id);
alter table public.ride_support_messages enable row level security;
revoke all on public.ride_support_messages from public, anon, authenticated;
grant select on public.ride_support_messages to authenticated;
grant select,insert,update,delete on public.ride_support_messages to service_role;
create policy ride_support_messages_owner_read on public.ride_support_messages for select to authenticated
  using (exists(select 1 from public.ride_support_tickets t where t.id=ticket_id and t.submitted_by=(select auth.uid())));
insert into public.ride_support_messages(ticket_id,author_role,body,created_at)
select id,'admin',left(btrim(admin_response),4000),coalesce(admin_responded_at,updated_at)
from public.ride_support_tickets where length(btrim(admin_response))>=2;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('ride-support','ride-support',false,5242880,array['image/png','image/jpeg','image/webp']);
create policy ride_support_upload_own on storage.objects for insert to authenticated
  with check (bucket_id='ride-support' and (storage.foldername(name))[1]=(select auth.uid())::text);
create policy ride_support_read_own on storage.objects for select to authenticated
  using (bucket_id='ride-support' and (storage.foldername(name))[1]=(select auth.uid())::text);

-- Legacy clients can still submit using INSERT, but cannot attach another user's ride or file.
create or replace function public.validate_support_ticket()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.app_role is null then
    new.app_role:=case when exists(select 1 from public.user_roles
      where user_id=new.submitted_by and role='driver') then 'driver' else 'customer' end;
    if new.ride_id is not null then
      select case when r.driver_id=new.submitted_by then 'driver' else 'customer' end
      into new.app_role from public.rides r where r.id=new.ride_id;
    end if;
  end if;
  if new.app_role is null or not exists(select 1 from public.user_roles
    where user_id=new.submitted_by and role::text=new.app_role) then
    raise exception 'Support role is unavailable' using errcode='42501';
  end if;
  if new.ride_id is not null and not exists(select 1 from public.rides r where r.id=new.ride_id and
    ((new.app_role='customer' and r.customer_id=new.submitted_by) or
     (new.app_role='driver' and r.driver_id=new.submitted_by))) then
    raise exception 'Ride is not available for this request' using errcode='42501';
  end if;
  if new.attachment_path is not null and (
    split_part(new.attachment_path,'/',1)<>new.submitted_by::text or
    not exists(select 1 from storage.objects o where o.bucket_id='ride-support' and o.name=new.attachment_path)
  ) then
    raise exception 'Attachment is unavailable' using errcode='42501';
  end if;
  if char_length(btrim(new.subject)) not between 2 and 160 or
     char_length(btrim(new.description)) not between 2 and 4000 then
    raise exception 'Support request length is invalid' using errcode='22023';
  end if;
  new.admin_unread:=true;
  return new;
end;
$$;
revoke all on function public.validate_support_ticket() from public,anon,authenticated;
create trigger validate_support_ticket before insert on public.ride_support_tickets
for each row execute function public.validate_support_ticket();

create or replace function public.record_support_admin_reply()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.admin_responded_at is distinct from old.admin_responded_at
     and length(btrim(new.admin_response))>=2 then
    insert into public.ride_support_messages(ticket_id,author_role,body)
      values(new.id,'admin',new.admin_response);
  end if;
  return new;
end;
$$;
revoke all on function public.record_support_admin_reply() from public,anon,authenticated;
create trigger record_support_admin_reply after update of admin_responded_at on public.ride_support_tickets
for each row execute function public.record_support_admin_reply();

create or replace function public.reply_to_support_ticket(p_ticket_id uuid,p_message_id uuid,p_body text,p_reopen boolean)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  ticket public.ride_support_tickets%rowtype;
begin
  select * into ticket from public.ride_support_tickets
    where id=p_ticket_id and submitted_by=(select auth.uid()) for update;
  if not found then raise exception 'Support request unavailable' using errcode='42501'; end if;
  if exists(select 1 from public.ride_support_messages where id=p_message_id and ticket_id=p_ticket_id) then return; end if;
  if ticket.status in ('closed','resolved') and not p_reopen then
    raise exception 'Reopen this request to reply' using errcode='22023';
  end if;
  insert into public.ride_support_messages(id,ticket_id,author_role,body)
    values(p_message_id,ticket.id,'owner',p_body);
  update public.ride_support_tickets
    set admin_unread=true,updated_at=now(),
      status=case when ticket.status in ('waiting_for_customer','resolved','closed') then 'in_progress' else ticket.status end
    where id=ticket.id;
end;
$$;
revoke all on function public.reply_to_support_ticket(uuid,uuid,text,boolean) from public,anon,authenticated;
grant execute on function public.reply_to_support_ticket(uuid,uuid,text,boolean) to authenticated;

revoke insert on public.ride_support_tickets from authenticated;
grant insert(id,ride_id,submitted_by,category,subject,description,status,priority,app_role,attachment_path)
on public.ride_support_tickets to authenticated;
