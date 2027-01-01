// Return only allowlisted classifications. Provider messages may include targets.
export function rejection(status: number, payload: unknown) {
  const error =
    (payload as { error?: { details?: unknown; message?: unknown } })?.error;
  const details = Array.isArray(error?.details) ? error.details : [];
  const code = details.find((d) =>
    d?.["@type"] ===
      "type.googleapis.com/google.firebase.fcm.v1.FcmError"
  )?.errorCode;
  if (code === "SENDER_ID_MISMATCH") return "SENDER_ID_MISMATCH";
  if (status === 404 && code === "UNREGISTERED") return "UNREGISTERED";
  if (
    code === "INVALID_ARGUMENT" && (
      details.some((d) =>
        Array.isArray(d?.fieldViolations) &&
        d.fieldViolations.some((v: { field?: string }) =>
          ["message.token", "message.fid"].includes(v.field ?? "")
        )
      ) ||
      /registration token|installation id/i.test(String(error?.message ?? ""))
    )
  ) return "INVALID_TARGET";
  if (status === 401) return "FCM_AUTH_FAILED";
  if (status === 403) return "FCM_PERMISSION_DENIED";
  if (status === 429) return "QUOTA_EXCEEDED";
  if (status >= 500) return "PROVIDER_UNAVAILABLE";
  return "REQUEST_REJECTED";
}

export function notificationTag(data:Record<string,string>){
 if(data.safety_event_id)return 'safety-'+data.safety_event_id;
 if(data.type==='ride_offer'||data.type==='ride_chain_offer')return data.offer_id||data.chain_offer_id;
 if(data.notification_source==='support_reply'&&data.ticket_id&&!data.type)return 'support-'+data.ticket_id;
 if(data.ride_id && ['driver_assigned','ride_arriving','ride_arrived','ride_start','ride_completed','ride_cancel','ride_cancelled','shared_auto_driver_assigned'].includes(data.type))return 'ride-'+data.ride_id;
 if(data.shared_auto_trip_id&&data.type==='shared_auto_route_updated')return 'shared-'+data.shared_auto_trip_id;
 return undefined;
}

export function androidSound(isOffer:boolean,tone?:unknown) {
  if (!isOffer) return {channel_id:"updates",sound:"default"};
  if (tone==="bold_pulse"||tone==="electric_pulse"||tone==="triple_strike") {
    return {channel_id:"ride_offers_"+tone,sound:"alvzyo_"+tone};
  }
  return {channel_id:"ride_offers",sound:"default"};
}
