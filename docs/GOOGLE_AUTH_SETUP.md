# Google Sign-In Setup — Alvzyo Ride

Google is the initial sign-in provider. Supabase Auth is the identity provider for all three apps. SMS OTP is deferred until the required provider and India DLT arrangements are completed.

## Implemented direction

- The shared Flutter auth package uses Supabase Google OAuth.
- Native Android sign-in exchanges a Google ID token directly. The generated Android manifests retain these optional callback schemes.
  - com.alvzyo.ride.customer://login-callback
  - com.alvzyo.ride.driver://login-callback
  - com.alvzyo.ride.admin://login-callback
- New users are assigned the customer role only.
- Driver approval and Admin role assignment are separate trusted operations.

## Owner actions

1. Create/select the Google Cloud project for Alvzyo Ride.
2. Configure OAuth consent/branding and basic identity scopes.
3. Create required Android and Web OAuth clients after package identifiers and signing fingerprints are finalized.
4. Enable Google in Supabase Auth provider settings.
5. Enter authorized client IDs and the OAuth client secret in the Supabase Dashboard only.
6. Register the Supabase callback URI shown in provider settings with Google Cloud. Do not guess it.
7. Allow the exact HTTPS account page URL in Supabase Auth Redirect URLs for browser sign-in. Android native sign-in does not require a browser redirect.
8. Test login on physical Android devices using both debug and release/Play signing fingerprints.

## Security

- Never place Google client secrets, Supabase service-role keys or database passwords in source code, GitHub or chat.
- Client IDs are identifiers, not passwords; restrict them to the correct app/platform.
- Do not put admin/driver role claims into user-editable metadata.
- A successful Google login alone does not make a user an Admin or approved driver.
- Keep SMS OTP disabled until the required DLT/provider setup is complete.
