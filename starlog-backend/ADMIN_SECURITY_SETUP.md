# Administrator Security Management — deployment notes

This update is additive. Apply `database/admin_security_management_migration.sql` in the Supabase SQL editor after taking a database backup.

## Super Admin bootstrap
The existing `admins` table remains the source of administrator authority. After the intended Super Admin has signed in and their row exists, promote that exact user in SQL:

```sql
UPDATE public.admins
SET role = 'super_admin'
WHERE lower(email) = lower('your-authorized-admin-email@example.com');
```

Do not promote an email supplied by an untrusted user. The Super Admin section is shown only when the backend reports `role = super_admin`; every security endpoint independently checks this role.

## Implemented in this ZIP
- Super Admin-only account list.
- Disable/reactivate administrator accounts; disabled accounts are rejected by `require_admin`.
- Attempted global Supabase sign-out and revocation of tracked session rows when disabling an account.
- PIN-reset-required flag (does not itself deliver or complete a PIN recovery flow).
- Tracked session listing and revocation.
- Login-event and administrator audit-log views.
- Security-management actions are written to `admin_audit_logs`.
- RLS enabled and direct client access revoked for security tables; backend service role is used.

## Important integration limitations
The current project's login flow is handled by Supabase Auth in the frontend. This patch does not add the separate five-digit administrator PIN + Brevo OTP challenge, nor does it instrument the existing login/OTP flow to populate `admin_login_events` or create `admin_security_sessions`. Therefore login history, failed attempts and session lists will remain empty until those authentication flows are integrated with these tables. A PIN reset flag is only a workflow marker, not a completed PIN reset.

Supabase access tokens are not tracked retroactively in `admin_security_sessions`. Global sign-out on account disable is requested from Supabase Auth, while immediate API denial is enforced by the disabled-account check.

Configure the backend service-role key only in the backend environment. Never put it in frontend files. Deploy the backend after applying the migration.
