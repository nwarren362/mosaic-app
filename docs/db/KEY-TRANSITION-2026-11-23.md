# Supabase key transition — 23 November 2026

Status: modern keys deployed and verified; legacy API keys disabled and rejected. ES256 signing is in use. **Final legacy signing-trust revocation remains pending until after 18:13:44 UTC / 19:13:44 Paris on 23 November**, subject to fresh-login acceptance and live rechecks. This follows the legacy service-role key appearing in a private browser tool trace; it was not committed or published. Never reproduce any key in reports, shell arguments, screenshots or raw populated-form snapshots.

## Applied checkpoint

- [Production redeployment](https://vercel.com/nwarren362s-projects/mosaic-app/3HCV1gu3vWiCLBotvZZX485U7bWy): source `590c452`, Ready. Modern public key verified in the published browser bundle; server key stored as a production-only Secret. Public key is configured for all Vercel environments; local private configuration also uses modern keys. Old immutable previews must be redeployed before reuse.
- [Monitor run 33](https://github.com/nwarren362/supabase-project-monitor/actions/runs/45221103202): Mosaic and WhatsOn pass. Only Mosaic's public-key secret was replaced.
- Legacy API-key pair disabled; fresh empty-data probes with each old key return 401. New public monitor and server review RPC checks return 200. Initial immediate checks saw propagation delay; later fresh probes verified rejection.
- Real IONOS mailbox login check passed after redeployment. Existing authenticated admin settings/review access passed after signing rotation. No contact email sent; agency and global delivery paused. Encryption key and stored mailbox password preserved.
- New signing key is ES256/in use; imported old HS256 key is previously used. Rotation completed at 16:58:44 UTC. Keep its remaining trust during the 75-minute expiry window; gateway disablement alone does not complete retirement. Fresh login UAT requested before revocation.
- An unused intermediate replacement secret appeared in a private reconnection snapshot; it was revoked before use. The final replacement was saved as Secret, with all populated-form observations sanitised. Temporary import files removed.

See [sanitised progress](audit/key-transition-progress-2026-11-23.json). The final guarded operational helper is `/private/tmp/mosaic-revoke-legacy-signing-trust.py`; it refuses execution before the recorded time or before fresh-login UAT passes, rechecks current expiry and key states, and verifies both modern access and rejection of legacy bearer trust. Re-read/review it before use; it is not an automatic scheduled action. After revocation, remove obsolete legacy environment variables and recheck the app/monitor. Do not re-enable exposed legacy access as an automatic rollback.

## Original read-only inventory

[Sanitised evidence](audit/key-transition-inventory-2026-11-23.json): legacy pair enabled; modern default publishable/secret keys exist; no Edge Functions, pg_cron or pg_net; no public function contains a literal legacy JWT; configured access-token expiry is 3600 seconds. Four prior migrations are applied; the email-review migration remains local. No pending email requests or delivery-history rows existed at inventory time.

Application changes prefer `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` and server-only `SUPABASE_SECRET_KEY`, retaining legacy-variable fallback for staging. The isolated browser fixture passes modern keys and deliberately invalid legacy values. Existing user authentication still uses Supabase Auth, not local verification with the legacy signing secret.

The separate local checkout `/Users/nigel/supabase-project-monitor` already supports modern public keys using only `apikey`. Its GitHub secret is named `MOSAIC_SUPABASE_PUBLISHABLE_KEY`, but the stored value cannot be retrieved from GitHub. Do not assume that name proves its type. Replace/verify that configuration and run the monitor before retiring legacy access; leave WhatsOn configuration unchanged.

## Release sequence

1. Obtain acceptance/release authorisation for the tested application and new review migration. Recheck live history, current key metadata, environment consumers and sender pause flags.
2. Save a dedicated modern secret securely for Mosaic's server and the modern publishable key for its browser in local/Vercel configuration. Include all still-supported preview/development consumers. Preserve the existing encryption key and leave global contact sending false. Deploy the compatible application while legacy access remains available.
3. Update the monitor's Mosaic public-key secret securely and run its read-only live check. Verify production login, authenticated tenant reads, ordinary-agent denial, admin mailbox settings/check and review queue. Existing browser tabs contain old bundled keys and must reload. Retire stale preview deployments or explicitly migrate them.
4. Check key last-used indicators and remaining consumers. Disable the legacy API-key pair only when migrated; verify modern access works and legacy requests fail. This switch affects both anon and service-role API keys. Re-enabling is an operational rollback that also restores exposed-key access, so it requires a deliberate security decision.
5. Follow Supabase's signing-key migration and revocation procedure to remove legacy JWT trust as well. Inspect the actual signing-key state first. With the inventoried one-hour access-token lifetime, Supabase advises at least one hour and fifteen minutes between rotation and legacy-secret revocation to avoid disrupting active users; re-evaluate if expiry/configuration changes. Verify session refresh, login, API/RLS and monitor after each stage. Record rotation/revocation timestamps and sanitised results, never key material.
6. Remove obsolete environment variables and securely retire temporary credential files. Confirm both gateway deactivation and signing-key revocation before marking exposed-key retirement complete. Mailbox-password encryption is independent and must not be changed by this work.

## Sources reviewed

- [Supabase: rotate leaked API keys](https://supabase.com/docs/guides/security/rotate-leaked-api-keys)
- [Migrate to publishable and secret API keys](https://supabase.com/docs/guides/getting-started/migrating-to-new-api-keys)
- [Signing-key migration, token lifetime and revocation](https://supabase.com/docs/guides/auth/signing-keys)
- [Legacy API-key enable/disable API](https://supabase.com/docs/reference/api/v1-update-project-legacy-api-keys)
