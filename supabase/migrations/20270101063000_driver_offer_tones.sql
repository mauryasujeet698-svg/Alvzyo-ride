-- NULL is an older installation with no custom notification channels.
alter table public.device_push_tokens add column offer_tone text
  check (offer_tone is null or (app_role='driver' and platform='android' and
    offer_tone in ('bold_pulse','electric_pulse','triple_strike')));

-- Resolve eligibility and the per-installation preference in one lookup.
-- No client can read tokens for another driver through this function.
create function public.driver_offer_targets(recipients uuid[])
returns table(id uuid, user_id uuid, token text, target_kind text, last_seen_at timestamptz, offer_tone text)
language sql stable security invoker set search_path='' as $$
  select d.id,d.user_id,d.token,d.target_kind,d.last_seen_at,
    case when p.availability_status in ('online','busy') and p.verification_status='approved'
      then d.offer_tone end
  from public.device_push_tokens d
  left join public.driver_profiles p on p.user_id=d.user_id
  where d.app_role='driver' and d.user_id=any(recipients[1:100])
$$;
revoke all on function public.driver_offer_targets(uuid[]) from public,anon,authenticated;
grant execute on function public.driver_offer_targets(uuid[]) to service_role;
