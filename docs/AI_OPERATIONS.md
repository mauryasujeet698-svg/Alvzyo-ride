# Assistant operations

The ride-ai Edge Function verifies the Supabase session. The gateway rechecks active profile, role, ticket or conversation ownership and capability before accessing data. App Check tokens are verified against the Firebase project and Android role. AI_REQUIRE_APP_CHECK=true requires valid attestation. Sideload testing can otherwise continue with authenticated role checks. Confirm Play distribution and registration before enabling mandatory enforcement.

Google Gemini uses GEMINI_API_KEY on the server, with Vertex authorization supported when that key is absent. Default model gemini-3.1-flash-lite. No secret or model SDK is needed on the device. The Edge response is buffered so policy checks run before display. Greetings, safety, clear service changes and common reads have local routing. A missing provider never blocks ride workflows. A failed support response leaves the durable ticket open.

## Privacy

Use Saved preferences to review and remove notes, or say “remember I prefer Hindi”, “forget my language” or “reset my memory”. Notes are a closed vocabulary per account and role. Plans and tasks are represented by topic and type. They cannot carry free-form prompts, addresses or commands. Only recent turns in the same conversation are included as untrusted context. New instructions replace the same preference. Deleting an admin conversation clears linked notes and conversational content while preserving audit metadata. Support records retain their existing ticket lifecycle.

The hourly job expires inactive admin chats and preferences after 180 days, strips old audit content, retains reports for 30 days and timing events for 14 days. Request limits in ride_intelligence.settings.limits default to 60 admin or 24 support turns per role per hour and 10,000 daily audit entries. AI cannot look up payments, change fares or read quote analytics. The legacy quote collector is a no-op.

## Controls and verification

Use Master and the role-specific switches in AI Controls. Monitoring uses one existing hourly PostgreSQL job. It computes 24-hour aggregates and review signals with no model calls. The last successful check is visible in Controls. Verify stale checks against cron.job_run_details. Suspicions are aggregate evidence only. No account penalties are automated. Security and database policies continue to apply with Master off.

Explicit single-vehicle changes with a complete instruction in an active pincode are immediate. Whole-area changes, parcels, multi-category edits, notifications, support replies and identity changes through chat need a fresh preview. The gateway locks targets and checks the snapshot again on confirmation. Existing rides are never updated. If a connection fails after sending, open History before issuing a separate command. No client can call the service-role gateway directly.

Use the CI privacy job for upgrade fixtures and authorization tests, and the database job for spatial dispatch and concurrent trip tests. The live-access job only sends anonymous requests. Never use real customer accounts or service areas as test fixtures.
