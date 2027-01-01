import { rejection } from "../functions/send-push/diagnostics.ts";

Deno.test("FCM distinguishes mismatches, authorization and bad targets without leaking provider text", () => {
  for (
    const [status, code, expected] of [
      [403, "SENDER_ID_MISMATCH", "SENDER_ID_MISMATCH"],
      [403, "", "FCM_PERMISSION_DENIED"],
      [401, "", "FCM_AUTH_FAILED"],
      [404, "UNREGISTERED", "UNREGISTERED"],
      [404, "", "REQUEST_REJECTED"],
      [400, "INVALID_ARGUMENT", "REQUEST_REJECTED"],
      [500, "", "PROVIDER_UNAVAILABLE"],
    ] as const
  ) {
    const body = {
      error: {
        message: "private",
        details: [{
          "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError",
          errorCode: code,
        }],
      },
    };
    if (rejection(status, body) !== expected) throw Error(expected);
  }
});

import {notificationTag} from '../functions/send-push/diagnostics.ts';
Deno.test('one Android tag per ride, independent support, offer and safety events',()=>{
 const tag=(type:string,ride_id='a')=>notificationTag({type,ride_id});
 if(tag('ride_arriving')!=='ride-a'||tag('ride_arrived')!==tag('ride_start')||tag('ride_completed','b')===tag('ride_completed')||tag('safety_alert')!==undefined||notificationTag({notification_source:'support_reply',ticket_id:'a'})!=='support-a'||notificationTag({type:'ride_offer',offer_id:'o'})!=='o')throw Error('notification identity');
});

import {androidSound} from '../functions/send-push/diagnostics.ts';
Deno.test("Online offer channels use only the three Android resources",()=>{
  for (const name of ['bold_pulse','electric_pulse','triple_strike']) {
    const cfg=androidSound(true,name);
    if(cfg.channel_id!=='ride_offers_'+name||cfg.sound!=='alvzyo_'+name)throw Error('tone mismatch');
    if(androidSound(false,name).channel_id!=='updates')throw Error('unrelated push');
  }
  for(const invalid of [null,undefined,'file:///audio','updates','',42]) {
    if(androidSound(true,invalid).sound!=='default'||androidSound(true,invalid).channel_id!=='ride_offers')throw Error('invalid tone');
  }
});
