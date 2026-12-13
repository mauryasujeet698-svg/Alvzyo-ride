import {Client} from 'pg'
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
import {randomUUID as uuid} from 'node:crypto'
// Run only in a fresh throwaway local PostgreSQL cluster, with pg installed.
// Arguments: search_and_registration.sql, progressive_search.sql.
// Spatial functions are stubbed here. progressive.mjs separately exercises PostGIS.
if(!process.env.PGHOST?.startsWith('/') || !process.env.PGDATABASE?.startsWith('alvzyo_test_'))throw Error('Local test database required')
const [admin,a,b]=await Promise.all([0,1,2].map(async()=>{const c=new Client({host:process.env.PGHOST,port:Number(process.env.PGPORT),user:process.env.PGUSER,database:process.env.PGDATABASE});await c.connect();return c}))
try{
 const schema=readFileSync(new URL('./dispatch.mjs',import.meta.url),'utf8').split('await db.exec(`')[1].split('`)')[0].replace('create extension postgis schema extensions;',`create domain extensions.geography as text;
 create function extensions.st_dwithin(text,text,integer) returns boolean language sql as 'select true';`)
 const migration=readFileSync(process.argv[2],'utf8')
 await admin.query(schema)
 await admin.query(migration)
 const sql=readFileSync(process.argv[3],'utf8')
 await admin.query("alter table rides add column estimated_distance_m int, add column parcel_description text;")
 await admin.query(sql.slice(0,sql.indexOf('CREATE OR REPLACE FUNCTION public.find_nearby_drivers')))
 await admin.query(sql.slice(sql.indexOf('CREATE OR REPLACE FUNCTION public.accept_ride_offer'),sql.indexOf('CREATE OR REPLACE FUNCTION public.set_driver_availability(')))
 await admin.query(`CREATE OR REPLACE FUNCTION public.reject_ride_offer(p_offer_id uuid, p_driver_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_offer public.ride_offers%rowtype;
begin
  select * into v_offer
  from public.ride_offers
  where id = p_offer_id and driver_id = p_driver_id
  for update;

  if not found or v_offer.status <> 'pending' or v_offer.expires_at <= now() then
    raise exception 'Ride offer is unavailable or expired' using errcode = 'P0001';
  end if;

  update public.ride_offers
  set status = 'rejected', responded_at = now()
  where id = p_offer_id;

  return jsonb_build_object('offer_id', p_offer_id, 'status', 'rejected');
end;
$function$
;
`)
 await admin.query("insert into service_areas values(1,true);insert into service_area_pincodes values('123456',1,1,true,null)")
 for(let i=0;i<10;i++){
 const ride=uuid(),drivers=[uuid(),uuid()],offers=[uuid(),uuid()]
 await admin.query("insert into rides values($1,'offered',null,now()-interval '35 seconds',1,1)",[ride])
 for(const [n,d] of drivers.entries()){
 await admin.query("insert into driver_profiles values($1,'offline','approved',1,null)",[d])
 await admin.query("insert into driver_locations values($1,'POINT(77 28)',now(),'x',5)",[d])
 await admin.query("insert into driver_service_pincodes values($1,1,'active')",[d])
 await admin.query("insert into ride_offers values($1,$2,$3,'pending',now()-interval '35 seconds',now()+interval '265 seconds')",[offers[n],ride,d])
 }
 if(i===0){
 await a.query('select reject_ride_offer($1,$2)',[offers[0],drivers[0]])
 assert.equal((await a.query('select availability_status from driver_profiles where user_id=$1',[drivers[0]])).rows[0].availability_status,'offline')
 await admin.query("update rides set status='cancelled' where id=$1",[ride])
 assert.equal((await a.query('select status from ride_offers where id=$1',[offers[1]])).rows[0].status,'withdrawn')
 console.log('Offline reject and cancellation passed')
 continue
 }
 await admin.query('begin')
 await admin.query('select id from rides where id=$1 for update',[ride])
 const requests=Promise.allSettled([a,b].map((c,n)=>c.query('select accept_ride_offer($1,$2)',[offers[n],drivers[n]])))
 await new Promise(resolve=>setTimeout(resolve,60))
 const locks=await admin.query("select count(*) from pg_stat_activity where wait_event_type='Lock' and query like 'select accept_ride_offer%'")
 await admin.query('commit')
 assert.equal(locks.rows[0].count,'2')
 const results=await requests
 assert.equal(results.filter(r=>r.status==='fulfilled').length,1)
 assert.deepEqual((await admin.query('select status from ride_offers where ride_id=$1 order by status',[ride])).rows.map(r=>r.status),['accepted','withdrawn'])
 }
 console.log('9 concurrent acceptance races passed')
}finally{await Promise.all([admin,a,b].map(c=>c.end()))}
