-- Contact only. Auth credentials and the pending identity snapshot are separate.
create function public.set_driver_contact(p_digits text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_digits is null or p_digits !~ '^[0-9]{10}$' then
    raise exception 'Enter exactly 10 digits' using errcode = '22023';
  end if;
  update public.profiles p set phone_e164 = '+91' || p_digits
  where p.id = auth.uid() and p.account_status = 'active'
    and exists (select from public.driver_profiles d where d.user_id = p.id
                and d.verification_status <> 'suspended');
  if not found then
    raise exception 'Active driver required' using errcode = '42501';
  end if;
end;
$$;
revoke all on function public.set_driver_contact(text) from public, anon;
grant execute on function public.set_driver_contact(text) to authenticated;

-- Storage still enforces owner access on every download.
create function public.my_driver_document_path(p_id uuid) returns text
language sql stable security definer set search_path = '' as $$
  select object_path from public.driver_documents
  where id = p_id and driver_id = auth.uid()
    and storage_bucket = 'driver-documents'
    and split_part(object_path, '/', 1) = auth.uid()::text;
$$;
revoke all on function public.my_driver_document_path(uuid) from public, anon;
grant execute on function public.my_driver_document_path(uuid) to authenticated;
