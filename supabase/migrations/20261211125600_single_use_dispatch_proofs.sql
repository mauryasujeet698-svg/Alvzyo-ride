-- The managed pg_net queue may retain PUBLIC grants from the extension owner.
-- Send a short-lived, single-use proof instead of the private signing key.
create table dispatch_private.consumed_proofs (
  nonce text primary key,
  consumed_at timestamptz not null default now()
);
revoke all on dispatch_private.consumed_proofs from public, anon, authenticated;

update dispatch_private.worker
set token = replacement.signing_key,
    hash = encode(extensions.digest(replacement.signing_key, 'sha256'), 'hex')
from (
  select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '') as signing_key
) as replacement;

create or replace function dispatch_private.schedule_proof()
returns text
language sql volatile security definer set search_path = ''
as $$
  select claims || '.' || encode(extensions.hmac(claims, token, 'sha256'), 'hex')
  from dispatch_private.worker
  cross join lateral (
    select floor(extract(epoch from clock_timestamp()))::bigint::text || '.' ||
      replace(gen_random_uuid()::text, '-', '') as claims
  ) proof;
$$;
revoke all on function dispatch_private.schedule_proof() from public, anon, authenticated;

create or replace function public.consume_dispatch_worker_proof(p_proof text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare issued_at bigint; nonce text; signing_key text; claims text;
begin
  if p_proof is null or p_proof !~ '^[0-9]{10}\.[0-9a-f]{32}\.[0-9a-f]{64}$' then
    return false;
  end if;
  issued_at:=split_part(p_proof,'.',1)::bigint;
  if to_timestamp(issued_at) not between now()-interval '60 seconds' and now()+interval '5 seconds' then
    return false;
  end if;
  nonce:=split_part(p_proof,'.',2);
  claims:=split_part(p_proof,'.',1)||'.'||nonce;
  select token into signing_key from dispatch_private.worker;
  if signing_key is null or
     encode(extensions.hmac(claims,signing_key,'sha256'),'hex')<>split_part(p_proof,'.',3) then
    return false;
  end if;
  delete from dispatch_private.consumed_proofs where consumed_at<now()-interval '2 minutes';
  insert into dispatch_private.consumed_proofs(nonce) values(nonce) on conflict do nothing;
  return found;
end;
$$;
revoke all on function public.consume_dispatch_worker_proof(text) from public, anon, authenticated;
grant execute on function public.consume_dispatch_worker_proof(text) to service_role;
revoke execute on function public.is_dispatch_worker(text) from service_role;

create or replace function dispatch_private.enqueue()
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (select 1 from public.rides where driver_id is null and status in ('requested','searching','offered')) then
    return;
  end if;
  perform net.http_post(
    url:='https://czbelhtemzklcmssumpc.supabase.co/functions/v1/ride-booking',
    headers:=jsonb_build_object('Content-Type','application/json','X-Dispatch-Worker',dispatch_private.schedule_proof()),
    body:='{"action":"advance_search_queue"}'::jsonb,
    timeout_milliseconds:=55000
  );
end;
$$;
