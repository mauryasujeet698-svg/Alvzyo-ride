# Alvzyo Ride owner setup requirements

Never commit service-role credentials to GitHub or include them in Flutter applications.

## Supabase and authentication

- Supabase project URL: `https://czbelhtemzklcmssumpc.supabase.co`.
- Android uses native Google sign-in and a token exchange. See [Google sign-in](GOOGLE_AUTH_SETUP.md) for the separate browser flow.
- Keep service-role credentials only in Supabase. Client builds use the public project URL and publishable key behind RLS.
- Assign Admin privileges only through trusted operations. New Google users receive the customer role.

## Android and maps

Follow the [signed build and Maps setup](ANDROID_BUILD_SETUP.md) and [Play checklist](PLAY_READINESS.md). Review external tile, search and routing capacity and terms before production traffic.

## Driver KYC storage

- The private `driver-documents` bucket is configured by database migrations, with a 5 MB limit and PDF/JPG/PNG MIME allow-list. No public bucket or public object URL is needed.
- Driver uploads are restricted to the driver's own user-ID folder and require a pending/under-review driver profile.
- The driver Edge Function registers metadata after verifying the uploaded object. Admin document previews use short-lived signed URLs.
- Required documents before Admin can approve a driver: driving licence, vehicle RC and vehicle insurance.
- Do not manually make this bucket public or grant broad Storage object access.

## Firebase Cloud Messaging

- Create three Android apps in the Firebase project using the Android application IDs `com.alvzyo.ride.customer`, `com.alvzyo.ride.driver` and `com.alvzyo.ride.admin`.
- Set repository Actions secrets `FIREBASE_API_KEY`, `FIREBASE_PROJECT_ID`, `FIREBASE_MESSAGING_SENDER_ID`, `FIREBASE_APP_ID_CUSTOMER`, `FIREBASE_APP_ID_DRIVER` and `FIREBASE_APP_ID_ADMIN`. Match each app ID to its Android package in Firebase. The APK workflow requires all six values before it builds.
- In Supabase Edge Function secrets, add `FCM_SERVICE_ACCOUNT_JSON` containing the complete Firebase service-account JSON. Enable the Firebase Cloud Messaging API for the project and grant the service account permission to send messages.
- The apps register FCM tokens after authenticated sign-in and remove the current token on sign-out. Ride offers, driver status changes, ride completion, customer cancellation and driver SOS events invoke the private `send-push` function. The function accepts only the Supabase service-role bearer token and sends through the FCM HTTP v1 API.
- Keep the Firebase service-account JSON only in Supabase secrets. Never put it in GitHub source, a Flutter build define, the mobile bundle or chat.
- Test notification permission, foreground delivery, background delivery, notification taps and token refresh on physical Android devices. Realtime continues to provide in-app live updates; push is the wake-up/alert channel.

## Service-area operations

- Create service areas and Indian PIN codes in Admin.
- Supply an operations-verified WGS84 GeoJSON Polygon or MultiPolygon for each pincode before activation.
- Configure fare rules and subscription/commission/hybrid models per pincode.
- Approve driver KYC documents, driver profile and service-pincode membership.
- Subscription and hybrid drivers require an active subscription before going online.

## Release

- Configure Android package signing and keep signing keystores/passwords in GitHub Actions secrets.
- Configure reliable hosted or self-hosted OSM tile, routing and geocoding services for production; do not rely on community demo endpoints for commercial availability.
- Complete physical-device location, background operation, notification, battery and network recovery tests before public release.
