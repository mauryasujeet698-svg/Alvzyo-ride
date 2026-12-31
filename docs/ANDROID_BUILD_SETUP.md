# Alvzyo Ride Android release setup

Use the Android release workflow on the tested branch after CI passes. The build generates Android project files, signs a universal APK, architecture-specific APKs and an Android App Bundle per application, and creates SHA-256 checksums. Keep the Admin application on a restricted distribution channel.

| App | Android package | Firebase app secret | Restricted Maps SDK secret |
|---|---|---|---|
| Customer | `com.alvzyo.ride.customer` | `FIREBASE_APP_ID_CUSTOMER` | `ANDROID_MAPS_KEY_CUSTOMER` |
| Driver | `com.alvzyo.ride.driver` | `FIREBASE_APP_ID_DRIVER` | `ANDROID_MAPS_KEY_DRIVER` |
| Admin | `com.alvzyo.ride.admin` | `FIREBASE_APP_ID_ADMIN` | None |

## Signing and identity

Retain the existing signing key and alias. Store the base64 keystore in `ANDROID_KEYSTORE_BASE64` and the matching values in `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`. With Play App Signing, installed Play builds use Google's app signing certificate. Register that certificate's SHA-1 for each Android OAuth and Maps client and SHA-1 / SHA-256 in Firebase. Preserve any required internal release fingerprints.

Use the existing `GOOGLE_WEB_CLIENT_ID`, `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`, `FIREBASE_API_KEY`, `FIREBASE_PROJECT_ID` and `FIREBASE_MESSAGING_SENDER_ID` configuration. Keep Supabase service credentials, Gemini credentials and server keys out of Android artifacts. Add a public, read-only HTTPS privacy policy as GitHub Actions variable `PRIVACY_POLICY_URL` and in each Play Console listing. The app link is compiled into the next build.

## Google Maps billing cutover

1. Link billing to the chosen Google Cloud project. Enable Maps SDK for Android. Enable Places API (New) only for Google place search. Set request quotas and budget alerts. Budget alerts do not cap spending.
2. Use separate Android keys restricted to Maps SDK for Android and the matching package and certificate pairs above. Add the two GitHub secrets. Keep `GOOGLE_MAPS_ENABLED` false until both sets of restrictions and certificates are ready. Adding billing or a key alone will not change any installed app.
3. Use a separate server key restricted to Places API (New). Configure Supabase Edge secrets `GOOGLE_PLACES_API_KEY` and `GOOGLE_PLACES_ENABLED=true` for production searches. Apply an IP restriction only when a stable approved egress address is available. Never use the Android keys here. Daily Places limits are 40 per account and 250 overall in Asia/Kolkata. Reassess quotas with a cost budget before expanding.
4. Set GitHub Actions variable `GOOGLE_MAPS_ENABLED=true` and create one new signed candidate. Test both apps from Play internal testing. Verify map tiles, attribution, autocomplete, selection, pin drop, route accuracy, denial of location, network failure and driver tracking. Verify server key restrictions in Cloud metrics. Google Places can be turned off independently. Changing the renderer requires another app build.
5. The current branch uses OpenStreetMap, Photon and OSRM by default. The switch covers Android maps and Google place search. Routes, navigation and server fare distances still use OSRM. Review the capacity and terms of external services before public traffic. The old Mapbox setup instructions and demo probes are historical.

See [Google security guidance](https://developers.google.com/maps/api-security-best-practices), [Places usage policies](https://developers.google.com/maps/documentation/places/web-service/policies) and the [release review](PLAY_READINESS.md).
