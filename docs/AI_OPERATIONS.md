# Alvzyo AI operations

The three Android applications use Firebase App Check and a Supabase session. On-demand requests use Firebase AI Logic with the Gemini Developer API and gemini-3.1-flash-lite. The Edge Function first authorizes a single turn. It treats the returned classification as untrusted, recovers the original command or ticket from Postgres, and validates all proposals. Approval expires in five minutes. Client-side summaries use an allowlist of numeric ride counts. Scheduled analysis still uses Vertex AI.

The voice permission reserves a future integration. No audio capture or streaming is enabled. A Live adapter must enforce fresh permission and ticket ownership, handle revocation and send text through the existing support flow. Device microphone consent, interruption handling, pricing and retention still need validation.

With Master and Operations enabled, the app measures selected quote views in distinct minutes using a pseudonymous account key, pincode, kilometre band and vehicle. This approximates similar searches. It cannot prove a route match or a reason for abandonment. Push metrics describe FCM send attempts, not handset delivery. The hourly cleanup removes measurements older than 25 hours. Neither measurement is used for pricing or dispatch.

Dispatch, authentication, GPS, settlement, support ticket creation and existing manual admin controls work independently.

## Activation

1. For optional scheduled monitoring only, in Google Cloud project `alvzyo-ride`, verify billing, enable `aiplatform.googleapis.com` (requires `serviceusage.services.enable`) and grant a dedicated runtime service account Vertex AI User (`roles/aiplatform.user`). Keep it separate from FCM. Use an authorized identity administrator for account creation, IAM binding and key management. For keyless access use a dedicated account such as alvzyo-gemini@alvzyo-ride.iam.gserviceaccount.com. Allow the exact subject alvzyo-supabase-edge-gemini on the existing supabase-edge-oidc provider, preserving its issuer, audience and existing FCM subject. Bind roles/iam.workloadIdentityUser on the Gemini account only to principal://iam.googleapis.com/projects/178250171089/locations/global/workloadIdentityPools/alvzyo-supabase-pool/subject/alvzyo-supabase-edge-gemini. Set GEMINI_WIF_SERVICE_ACCOUNT to the new email in Edge secrets. The existing server-side issuer signs a five-minute assertion. Keep FCM privileges separate.
2. Only for legacy deployments without federation, store the service account JSON exclusively in Supabase Edge Function secrets as `GEMINI_SERVICE_ACCOUNT_JSON`. Rotate it per project policy. Select a global Vertex model with function calling and JSON output via `GEMINI_MODEL` if the default `gemini-3.1-flash-lite` is unavailable. A HEAD request to ride-ai tests secret presence only. HTTP 204 does not prove authorization.
3. Register Customer, Driver and Admin in Firebase App Check with Play Integrity and the release signing SHA-256. Verify the app recognition and licensing settings work for your distribution channel. For debug builds register individual debug tokens privately. Set `AI_APP_CHECK_IDS` in Edge secrets to the three comma-separated Firebase app IDs. Never store debug tokens in source or release builds.
4. Verify a signed-in Admin can open AI Controls. Turn on Master, Assistant and Operations analysis for the following test. Ask for yesterday's rolling 24-hour summary using “Show the last 24 hours”. Verify a non-admin cannot open controls. Check App Check rejections, quota and model errors before enabling other switches. Use a staging project for mutations. All thirteen controls default off. Switching any control invalidates outstanding previews.
5. Enable support per role. Verify a routine question and one follow-up, then a human handoff. Original tickets remain durable and may briefly appear in the unresolved queue during classification. Resolved cases stay available in history. Sensitive cases bypass model classification. Third-party operations and KYC decisions remain manual.
6. Monitoring runs at minute 7 each hour. It requires both master and monitoring. Reports cover a rolling 24 hours and expire after 30 days. The panel groups recent warning and critical alerts by issue. No automatic fare or service changes follow an alert.

## Limits and recovery

Each account has an hourly ceiling of six support requests or 30 assistant requests counting recent audit entries. The daily global ceiling is 500 audit entries for these interactions. Monitoring samples at most hourly and skips unchanged successful summaries. The assistant only supports exact single-target writes. Fare updates use INR per km and existing fare publication. New pincodes start inactive. Notifications are limited to an admin self-test.

Disable Master to suspend new AI work. If App Check setup prevents access, an authorized database administrator can set the master flag to false in ride_intelligence.settings and expire proposed audit rows. Retain audit records according to the project's privacy policy. Do not delete the support history.

## Local database test

With Node and @electric-sql/pglite installed, run from the repository root

```sh
node supabase/tests/ai.mjs supabase/migrations/202612110838* supabase/migrations/20261214140000_ai_operations.sql supabase/migrations/20261215000200* supabase/migrations/20261216000[234]00*
```

The isolated test exercises the SQL gateway with fixture roles and data. It makes no Vertex calls. Use the live model only after project enrollment and controlled activation.
