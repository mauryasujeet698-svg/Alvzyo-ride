import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {PGlite} from '@electric-sql/pglite';
const db=new PGlite();
try {
  await db.exec(`
    create role authenticated; create role anon; create role service_role;
    create table device_push_tokens(id uuid default gen_random_uuid(),user_id uuid,token text,app_role text,
        platform text,last_seen_at timestamptz,target_kind text);
    create table driver_profiles(user_id uuid,availability_status text,verification_status text);
  `);
  await db.exec(readFileSync('supabase/migrations/20270101063000_driver_offer_tones.sql','utf8'));
  const driver=crypto.randomUUID(),other=crypto.randomUUID();
  await db.exec(`
    insert into driver_profiles values('${driver}','online','approved');
    insert into device_push_tokens(user_id,token,app_role,platform,offer_tone) values
      ('${driver}','A','driver','android','electric_pulse'),
      ('${driver}','B','driver','android',null),
      ('${driver}','C','customer','android',null),
      ('${other}','D','driver','android','triple_strike');`);
  const alerts=async()=> (await db.query(`select token,offer_tone from driver_offer_targets(array['${driver}'::uuid]) order by token`)).rows;
  const expected=[{token:'A',offer_tone:'electric_pulse'},{token:'B',offer_tone:null}];
  assert.deepEqual(await alerts(),expected);
  await assert.rejects(db.exec("update device_push_tokens set offer_tone='arbitrary' where token='A'"));
  await assert.rejects(db.exec("update device_push_tokens set offer_tone='bold_pulse' where token='C'"));
  await db.exec("update driver_profiles set availability_status='busy'");
  assert.deepEqual(await alerts(),expected);
  await db.exec("update driver_profiles set availability_status='offline'");
  assert.deepEqual(await alerts(),expected.map(r=>({...r,offer_tone:null})));
  for (const role of ['anon','authenticated','service_role']){
    const {rows}=await db.query(`select has_function_privilege('${role}','driver_offer_targets(uuid[])','EXECUTE') ok`);
    assert.equal(rows[0].ok,role==='service_role');
  }
  console.log('PASS online, busy, offline, legacy, role and installation-specific sound routing');
} finally { await db.close(); }
