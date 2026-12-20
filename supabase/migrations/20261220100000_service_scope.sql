-- Reuse the gateway's role, capability, expiry, replay and stale preview guards.
do $patch$
declare src text := pg_get_functiondef('public.ride_ai_gateway(uuid,text,jsonb)'::regprocedure);
begin
src:=replace(src,$a$elsif target='get_pincode' then$a$,$b$
 elsif target in ('enable_service','disable_service') and input ? 'vehicles' then
   if jsonb_typeof(input->'vehicles') <> 'array' or jsonb_array_length(input->'vehicles')=0 then raise exception 'Specify categories'; end if;
   perform 1 from public.service_area_pincode_vehicles where pincode_id=pin.id for update;
   select jsonb_build_object('pincode',pin.pincode,'active',pin.is_active,'categories',
     jsonb_agg(jsonb_build_object('id',v.id,'name',v.name,'code',v.code,'before',coalesce(s.is_enabled,false),'after',target='enable_service') order by v.id))
   into current_row from public.vehicle_categories v left join public.service_area_pincode_vehicles s on s.pincode_id=pin.id and s.vehicle_category_id=v.id
   where v.is_active and (input->'vehicles'='["*"]'::jsonb or (input->'vehicles') ? lower(v.code));
   if current_row->>'categories' is null or (input->'vehicles'<>'["*"]'::jsonb and jsonb_array_length(current_row->'categories')<>jsonb_array_length(input->'vehicles')) then raise exception 'Unknown or duplicate category. Check active vehicles';end if;
 elsif target='get_pincode' then$b$);
src:=replace(src,$a$elsif cap='service' then$a$,$b$
 elsif cap='service' and input ? 'vehicles' then
   insert into public.service_area_pincode_vehicles(pincode_id,vehicle_category_id,is_enabled)
   select pin.id,(v->>'id')::bigint,target='enable_service' from jsonb_array_elements(current_row->'categories') v
   on conflict(pincode_id,vehicle_category_id) do update set is_enabled=excluded.is_enabled;
   if exists(select 1 from jsonb_array_elements(current_row->'categories') v left join public.service_area_pincode_vehicles s on s.pincode_id=pin.id and s.vehicle_category_id=(v->>'id')::bigint where s.is_enabled is distinct from (target='enable_service')) then raise exception 'Service verification failed'; end if;
 elsif cap='service' then$b$);
src:=replace(src,'jsonb_agg(body)','jsonb_agg(body order by created_at,id)');
src:=replace(src,$a$'ride',(select jsonb_build_object('status',status$a$,$b$'linkedRide',t.ride_id,'ride',(select jsonb_build_object('status',status$b$);
if position('Service verification failed' in src)=0 or position('Unknown or duplicate category' in src)=0 or position('linkedRide' in src)=0 then raise exception 'Gateway changed';end if;
execute src;
end $patch$;
