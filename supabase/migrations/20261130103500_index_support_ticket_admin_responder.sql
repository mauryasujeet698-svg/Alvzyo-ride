-- Cover the admin_responses foreign key lookup flagged by Supabase performance advisor.
create index if not exists ride_support_tickets_admin_responded_by_idx
  on public.ride_support_tickets (admin_responded_by)
  where admin_responded_by is not null;
