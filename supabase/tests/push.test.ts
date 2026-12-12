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
