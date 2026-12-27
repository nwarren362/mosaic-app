# Workflow recovery — 26 November 2026

Status: implemented and verified locally. The user accepted the task completion fix after confirming that the inline note field worked and the task completed. The coordinated app and database release is pending.

## Changes

- Gig confirmation/cancellation now records its event, history and follow-up task in the same transaction as the status change. Both the gig detail and artist inline editor are covered. Repeated same-status saves and concurrent transitions do not duplicate follow-ups.
- Task editing, completion and escalation use a tenant-authorized database operation. Request receipts make retries safe after a lost response; stale edits are rejected instead of overwriting newer changes. Existing notes and metadata survive completion.
- Partial legacy escalation events can recover their missing history/flag. Failed operations show persistent recovery guidance; counters reload authoritative data.
- Replaced the invisible native completion-note popup with an inline optional-note form. The reported stuck “Completing…” state was reproduced; completion through the replacement form succeeded.

## Verification

- 53 native PostgreSQL workflow assertions, 15 client recovery assertions and 55 existing archive assertions passed (123 total).
- Production build and TypeScript passed. Focused lint had no errors and two existing image warnings.
- Isolated browser acceptance covered failed saves and retries, manual/automatic escalation, both gig editors, generated follow-ups, completion and a narrow mobile completion form without horizontal overflow.
- Sample browser data is isolated from Supabase. Run `node scripts/db/run-workflow-ui-fixture.mjs`; use http://localhost:3001 with `agent1@example.test` / `test`. Failure injection is controlled by `node scripts/db/workflow-ui-control.mjs fail` or `pass`; leave it in `pass` for normal acceptance.

## Release boundaries and remaining work

Apply `supabase/migrations/20261126000000_workflow_recovery.sql` only as part of an authorized coordinated app/database release. Review shared schema compatibility and historical partial/missing workflows first; this change does not backfill all past missing follow-ups. Reload old browser tabs after deployment because legacy lifecycle-event inserts are then blocked.

Automatic overdue escalation still runs when Tasks loads/reloads; no scheduler or email delivery was added. Follow-ups remain limited to actual transitions to confirmed/cancelled. Other descriptive gig audit entries remain best-effort client writes. The unused legacy shared completion helper is outside this behavioral change; active Tasks completion preserves metadata through the new RPC.
