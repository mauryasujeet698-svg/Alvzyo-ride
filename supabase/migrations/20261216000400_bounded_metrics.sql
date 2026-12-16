-- Only selected quote views are counted. No route geometry or individual
-- addresses are retained. Client measurements are advisory, never fare inputs.
create table ride_intelligence.quote_views(
 bucket timestamptz, viewer text, pin bigint, vehicle bigint, km integer,
 fare numeric, available boolean, primary key(bucket,viewer,pin,vehicle,km)
);
create table ride_intelligence.push_counts(
 bucket timestamptz primary key, attempts bigint, accepted bigint, rejected bigint
);
revoke all on ride_intelligence.quote_views,ride_intelligence.push_counts from public,anon,authenticated;
create function public.note_quote_view(p_pin text,p_vehicle bigint,p_metres integer,p_fare numeric,p_available boolean)
returns void language plpgsql security definer set search_path='' as $$
declare viewer_key text;
begin
 if auth.uid() is null or p_metres is null or p_fare is null or p_metres not between 1 and 1000000 or p_fare not between 0 and 100000 then return;end if;
 select md5(job_token::text||auth.uid()::text) into viewer_key from ride_intelligence.settings
 where flags @> '{"master":true,"operations":true}';
 if not found then return;end if;
 if (select count(*) from ride_intelligence.quote_views where viewer=viewer_key and bucket>now()-interval '1 hour')>=60 then return;end if;
 insert into ride_intelligence.quote_views
 select date_trunc('minute',now()),viewer_key,p.id,v.id,p_metres/1000,p_fare,p_available
 from public.service_area_pincodes p join public.vehicle_categories v on v.id=p_vehicle
 where p.is_active and v.is_active and p.pincode=p_pin on conflict do nothing;
end;
$$;
create index quote_view_limits on ride_intelligence.quote_views(viewer,bucket);
revoke all on function public.note_quote_view from public,anon;
grant execute on function public.note_quote_view to authenticated;

create function public.count_push_attempts(attempted int,sent int,failed int) returns void
language sql security definer set search_path='' as $$
 insert into ride_intelligence.push_counts as c
 select date_trunc('minute',now()),attempted,sent,failed from ride_intelligence.settings
 where flags @> '{"master":true,"operations":true}' and attempted>0
 on conflict(bucket) do update set attempts=c.attempts+excluded.attempts,
 accepted=c.accepted+excluded.accepted,rejected=c.rejected+excluded.rejected;
$$;
revoke all on function public.count_push_attempts from public,anon,authenticated;
grant execute on function public.count_push_attempts to service_role;

select cron.schedule('expire-ride-ai-metrics','21 * * * *',
 $$delete from ride_intelligence.quote_views where bucket<now()-interval '25 hours';
   delete from ride_intelligence.push_counts where bucket<now()-interval '25 hours';$$);

create function public.ai_metrics(p_actor uuid,p_turn uuid,p_tool text,p_period text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare output jsonb; salt text; since_at timestamptz;
begin
 select job_token::text into salt from ride_intelligence.settings where
 flags @> '{"master":true,"assistant":true,"operations":true}' for update;
 if not found or not exists(select from public.user_roles r join public.profiles p on p.id=r.user_id
   where p.id=p_actor and p.account_status='active' and r.role='admin') then
   return '{"error":"Operations analysis disabled"}';end if;
 perform from ride_intelligence.audit where actor=p_actor and id=p_turn and tool='ask'
 and state='pending' and created_at>now()-interval '5 minutes' for update;
 if not found then return '{"error":"Request expired"}';end if;
 since_at:=case when p_period='today' then date_trunc('day',now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'
   else now()-interval '24 hours' end;
 if p_tool='get_notification_health' then
   select jsonb_build_object('FCM attempts',sum(attempts),'accepted by FCM',sum(accepted),
    'rejected',sum(rejected),'unconfirmed',sum(attempts-accepted-rejected),
    'scope','Recorded sends only. Device delivery is unverified.') into output
   from ride_intelligence.push_counts where bucket>=since_at;
 elsif p_tool='get_quote_conversion' then
   with repeats as (
     select viewer,pin,vehicle,km,min(bucket) first_seen,avg(fare) price,bool_or(available) supply
     from ride_intelligence.quote_views where bucket>=since_at
     group by viewer,pin,vehicle,km having count(*)>=3
   ), bookings as (
     select md5(salt||customer_id::text) viewer,pincode_id pin,vehicle_category_id vehicle,
       estimated_distance_m/1000 km,max(created_at) booked
     from public.rides where created_at>=since_at group by 1,2,3,4
   )
   select jsonb_build_object('repeat groups',count(*),'without a subsequent booking',count(*) filter(where booked is null or booked<first_seen),
    'with supply reported',count(*) filter(where supply),'mean displayed INR',round(avg(price),2),
    'scope','Selected quote in 3+ distinct minutes by account, pickup pincode, vehicle and kilometre band. Approximate matches only. Compare availability before considering a promotion. Price sensitivity is unknown.')
   into output from repeats left join bookings using(viewer,pin,vehicle,km);
 else raise exception 'Unsupported analysis';end if;
 update ride_intelligence.audit set tool=p_tool,params=jsonb_build_object('period',p_period),state='success',result=output where id=p_turn;
 return jsonb_build_object('result',output);
end;
$$;
revoke all on function public.ai_metrics from public,anon,authenticated;
grant execute on function public.ai_metrics to service_role;
