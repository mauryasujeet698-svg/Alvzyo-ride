create schema storage;
create table storage.objects(bucket_id text, name text, owner_id text, metadata jsonb);
create function storage.foldername(text) returns text[] language sql as $$select string_to_array($1,'/')$$;
create table driver_documents(driver_id uuid, document_type text, storage_bucket text,object_path text,
 verification_status text,reviewed_by uuid,reviewed_at timestamptz, expires_at date);
create function public.driver_ride_transition(uuid,uuid,text,text) returns jsonb language sql as $$
 update public.rides set status='cancelled' where id=$1 and driver_id=$2;
 insert into public.ride_events(ride_id,actor_user_id,event_type,details) values($1,$2,'driver_cancelled','{}');
 select '{"ok":true}'::jsonb;
$$;
alter table driver_documents add column id uuid default gen_random_uuid();
