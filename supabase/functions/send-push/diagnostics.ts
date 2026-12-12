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
