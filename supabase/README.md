# Atomic image-scan quota rollout

**Do not deploy the associated backend code before the migration succeeds.**
The existing backend uses legacy app_metadata and does not enforce the new counter.

1. Identify the production Supabase project used by the deployed backend, and
   confirm the backend uses the server-only service_role credential.
2. Check whether other live backend services use the same project; coordinate
   their update or retirement to prevent bypassing the new quota.
3. Apply `migrations/202612250001_atomic_scan_quota.sql` once in the identified
   project's migration process. It creates two new RLS-protected tables and a
   service-role-only RPC, and seeds current-day legacy counts without changing
   user metadata. It uses a UTC calendar day and a two-minute reservation lease.
4. Verify the migration and RPC permissions. Use only dedicated test users for
   quota or concurrency checks. Keep the migration-to-deploy interval short:
   legacy scans between migration and deployment will not update the new counter.
5. Merge and deploy the backend, verify health, and test image identification,
   five-scan exhaustion, failed scan refund, quota display, and competing requests
   in a controlled test environment. Verify manual nutrition remains unchanged.
6. If the backend must be rolled back, the new tables can remain in place.
   Rolling back to the old implementation reintroduces its quota race and
   timezone issue. Coordinate any subsequent cutover; do not rerun migration
   or delete counters as a routine rollback.

Local JavaScript tests: `node --test test/scanQuota.test.js`.
No new backend npm dependency is required.
