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
