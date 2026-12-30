# PhysioCare - Supabase backend

This folder turns the single-file prototype into a real multi-user app backed by Supabase (Postgres + Auth + Row Level Security).

| File | Purpose |
| --- | --- |
| `schema.sql` | Tables, indexes, RLS policies, grants, server-side rules (RPCs), seeded clinic data and the `pg_cron` automation job. Safe to re-run. |
| `seed-demo-users.mjs` | One-off Node script (no dependencies) that creates the demo login accounts in Supabase Auth and links them to the seeded rows. Uses a secret key from an environment variable only. |
| `cleanup-test-data.sql` | Optional SQL Editor script for after automated tests: deletes test-created rows (appointment ids `a-…`, walk-in patient ids `p-…`, extra services) and restores the seeded rows the tests touched (Ana's profile, visit `m4`, fresh 2-hour holds on the future seeded pending requests). Never touches real data. |

Project URL: `https://vmmdfqcwibdciuvjzour.supabase.co`
Publishable key (safe for the browser, already embedded in `index.html`): `sb_publishable_zSeNkFB2a9kzL4zYRcnnNA_UM7BPWXd`

> Never put the **secret** / `service_role` key in `index.html`, in this repo, or in a chat. The browser only ever uses the publishable key.

---

## Step 1 - Install the schema (once)

1. Open the Supabase dashboard for project `vmmdfqcwibdciuvjzour`.
2. Go to **SQL Editor -> New query**.
3. Paste the **whole** contents of `supabase/schema.sql` and click **Run**.
4. You should see *Success. No rows returned*.

The script creates the tables, enables RLS, revokes direct write access, creates the RPC functions and inserts the demo clinic (3 staff, 9 patients, 5 services, 5 videos, 44 appointments, 7 exercise plans, 2 schedule overrides, notification samples). It is idempotent - running it again never duplicates or overwrites your data.

The seeded dates are relative to the day you run it, so "today" always has a realistic schedule.

## Step 2 - Create the demo logins (once)

The demo accounts have to be confirmed in Supabase Auth (the project requires e-mail confirmation for self-sign-up, which a script does not need to go through).

1. In the dashboard open **Project Settings -> API Keys** and copy a **secret key** (`sb_secret_...`, formerly called `service_role`).
2. From the repository root, in **PowerShell**:

   ```powershell
   $env:SUPABASE_SERVICE_ROLE_KEY = "sb_secret_PASTE_YOURS_HERE"
   node supabase/seed-demo-users.mjs
   Remove-Item Env:SUPABASE_SERVICE_ROLE_KEY
   ```

   or in **bash**:

   ```bash
   SUPABASE_SERVICE_ROLE_KEY="sb_secret_PASTE_YOURS_HERE" node supabase/seed-demo-users.mjs
   ```

Expected output ends with:

```
Auth users ready: 12 created, 0 already existed (password reset to the demo password, email confirmed).
...
All four one-click demo accounts are linked and ready.
```

What the script does (and is safe to re-run):

- creates/updates the 12 demo auth users (3 staff + the 9 seeded patients), pre-confirmed, password `demo123`, flagged `app_metadata.physiocare_provisioned = true`;
- links each auth user to its seeded `staff` / `patients` row (`user_id`), clears the other link, and removes any stray patient rows the auth user may have been linked to by an older trigger;
- upserts the matching `profiles` row (the role mapping used by RLS).

If you prefer to create users by hand: **Authentication -> Users -> Add user -> Create new user**, tick *Auto Confirm User*, set password `demo123`, then run the script above anyway to link them. Because their e-mail already exists in the seeded `staff` / `patients` rows, the sign-up trigger skips them (no duplicate row, nothing auto-linked); the script does the linking.

### Demo logins (password `demo123`)

| Role | Name | E-mail |
| --- | --- | --- |
| Patient | Ana Cruz | `ana@example.com` |
| Therapist | Dr. Maya Reyes | `maya@physiocare.demo` |
| Therapist | Dr. Leo Santos | `leo@physiocare.demo` |
| Clinic admin / front desk | Clara Domingo | `admin@physiocare.demo` |

`ben@`, `carla@`, `dan@`, `ella@`, `fe@`, `gino@`, `marco@` and `liza@example.com` are also seeded as patients with the same password.

## Step 3 - Verify

Run this in PowerShell (uses only the publishable key):

```powershell
$base = "https://vmmdfqcwibdciuvjzour.supabase.co"
$anon = "sb_publishable_zSeNkFB2a9kzL4zYRcnnNA_UM7BPWXd"

function Get-ClinicState($email) {
  $tok = (Invoke-RestMethod -Method Post -Uri "$base/auth/v1/token?grant_type=password" -Headers @{ apikey = $anon } -ContentType "application/json" -Body (@{ email = $email; password = "demo123" } | ConvertTo-Json)).access_token
  Invoke-RestMethod -Method Post -Uri "$base/rest/v1/rpc/get_clinic_state" -Headers @{ apikey = $anon; Authorization = "Bearer $tok" } -ContentType "application/json" -Body '{}'
}

$maya = Get-ClinicState "maya@physiocare.demo"
"therapist: staff=$($maya.staff.Count) patients=$($maya.patients.Count) appointments=$($maya.appointments.Count) plans=$($maya.patientExercises.Count)"
$ana = Get-ClinicState "ana@example.com"
"patient: ownPatients=$($ana.patients.Count) ownPlans=$($ana.patientExercises.Count) busyRows=$(($ana.appointments | Where-Object { $_.id -like 'busy-*' }).Count)"
```

Expected:

```
therapist: staff=3 patients=9 appointments=44 plans=7
patient: ownPatients=1 ownPlans=3 busyRows=<some number>
```

The patient snapshot contains only Ana's own patient record, appointments, exercise plans and notifications. Other patients' active bookings appear only as anonymised `busy-*` placeholders (no name, no patient id, no service) so the availability calendar still counts beds correctly.

A quick auth-only check without PowerShell:

```bash
curl -s -X POST "https://vmmdfqcwibdciuvjzour.supabase.co/auth/v1/token?grant_type=password" \
  -H "apikey: sb_publishable_zSeNkFB2a9kzL4zYRcnnNA_UM7BPWXd" -H "Content-Type: application/json" \
  -d '{"email":"maya@physiocare.demo","password":"demo123"}'
```

## Security model

- **Tables are read-only for the browser.** RLS is enabled on every table. `anon` has no table access at all; `authenticated` has `SELECT` only, scoped by policy:
  - patients: own row (`user_id = auth.uid()`); staff: all rows
  - appointments, exercise plans, completions, reports, consents: own records; staff: all
  - notifications: own patient notifications, or staff-audience notifications for staff
  - `profiles`: own row only
  - clinic settings, staff directory, services, videos, schedule overrides: readable by any signed-in user
- **Every write goes through a `SECURITY DEFINER` function** with `EXECUTE` granted only to the intended role. There are no `INSERT/UPDATE/DELETE` grants on tables or sequences for `anon`/`authenticated`.
- **Rules enforced in the database, not just the UI:**
  - capacity = `min(beds, therapists_on_duty)` per 30-minute block, checked against approved visits plus live pending holds, with a transaction-level advisory lock per date so two patients cannot grab the last bed;
  - pending requests hold a bed for `hold_minutes` (default 120) and expire automatically, releasing the bed and notifying the patient;
  - online booking requires RA 10173 consent, is limited to 60 days ahead, blocks overlapping appointments and caps each patient at 3 live pending requests;
  - only the patient's **assigned therapist** can edit clinical notes, prescribe/edit/archive/remove exercise plans (`patients.therapist_id = caller`), even for an admin; only an admin can reassign patients;
  - patients can only read/confirm/reschedule/cancel their own appointments and only check in / report on their own active plans;
  - only an admin can change clinic settings, scheduling rules, reminder settings and services; a service with upcoming appointments cannot be deactivated; a video used by an active exercise plan cannot be deleted; therapists (not the admin) manage the video library;
  - schedule overrides and rule changes are rejected if they would strand or double-book existing appointments (same checks as the UI);
  - a patient rescheduling an appointment sends it back to `Pending` with a fresh hold; staff rescheduling an approved visit keeps it approved.
- **Auth trigger:** `auth.users` insert -> `handle_new_user()` creates a patient row + profile (assigned to the least-loaded active therapist, records consent if provided). Accounts flagged `physiocare_provisioned` in `app_metadata` (only settable with a secret key) are skipped and linked by the seed script. Supabase Auth writes `app_metadata` with a follow-up `UPDATE`, not in the `INSERT`, so the trigger also skips any e-mail that already exists in `staff` or `patients` (the seeded demo rows, accounts created by the seed script, or patients pre-registered by the clinic): it never creates a duplicate patient row and never auto-links a self-sign-up to an existing chart. The seed script relinks those demo accounts; for a real pre-registered patient, the clinic links the account manually.
- `auth.uid()` is the only identity source; nothing trusts a user id or role sent from the browser.

### RPC surface (all called with `POST /rest/v1/rpc/<name>`)

`public_bootstrap()` (anon allowed - clinic name + demo account availability), `get_clinic_state()`, `run_clinic_automations()`,
`book_appointment`, `book_walkin`, `approve_appointment`, `reject_appointment`, `cancel_appointment`, `reschedule_appointment`, `confirm_attendance`, `complete_appointment`, `miss_appointment`, `send_manual_reminder`, `mark_notifications_read`,
`save_my_profile`, `save_clinical_notes`, `reassign_patient`,
`save_clinic_settings`, `save_scheduling_rules`, `save_reminder_settings`, `save_schedule_override`, `reset_schedule_override`,
`save_service`, `set_service_active`,
`save_video`, `delete_video`,
`assign_exercise`, `update_exercise`, `archive_exercise`, `remove_exercise`, `complete_exercise`, `send_exercise_report`.

Internal helpers (`free_for`, `used_at`, `sched_for`, `conflict_for_day`, `expire_holds`, JSON builders, trigger functions) are **not** executable by `anon` or `authenticated`; they are revoked from `PUBLIC` and only run inside the definer functions above.

## Automation & reminders

- `run_clinic_automations()` expires elapsed holds and creates due day-before / same-day reminders (one per visit per kind, enforced by a partial unique index). It is called by the mutation RPCs, by `save_reminder_settings`, and by the app when it loads/polls.
- The last block of `schema.sql` schedules it every minute with `pg_cron` if the extension is available in your project (**Database -> Extensions -> pg_cron**). If it is not enabled yet, that block only raises a notice - nothing fails. To enable: turn on `pg_cron` in the dashboard and re-run `schema.sql`, or run once:
  ```sql
  select cron.schedule('physiocare-automations', '* * * * *', 'select public.run_clinic_automations();');
  ```
- Reminder rows are labelled with the selected channels (`Email`, `SMS`, `Email + SMS` or `In-app`) and always land in the patient's in-app notification list. **Actual e-mail/SMS delivery is not included**: that needs an external provider (for example a Supabase Edge Function or database webhook calling Resend/Twilio) triggered on `notifications` inserts. The channel label is what the prototype displays as the reminder log.

## Common questions

- **"The schema is not installed yet"** when running the seed script -> run `supabase/schema.sql` in the SQL Editor first (in the `vmmdfqcwibdciuvjzour` project).
- **"Supabase rejected the service key (401)"** -> you copied the publishable key or a truncated key; copy the secret key from Project Settings -> API Keys.
- **"duplicate key value violates unique constraint patients_email_lower_key"** while seeding -> your project has an older copy of the sign-up trigger (Supabase Auth inserts the auth user before writing `app_metadata`). Re-run the current `schema.sql`, then run the seed script again; it also removes any stray patient rows the old trigger created for the demo staff accounts.
- **"permission denied for table clinic_settings (403)"** -> the secret key is fine, but `service_role` has no table privileges in your project. Re-run the "Backend (service_role) privileges" block at the end of `schema.sql` in the SQL Editor (or re-run the whole `schema.sql`, it is safe), then run the seed script again. Never paste the secret key into chat, an issue, or `index.html`: if it leaks, revoke it under Project Settings -> API Keys and create a new secret key.
- **Re-running `schema.sql`** is safe: tables use `IF NOT EXISTS`, functions use `CREATE OR REPLACE`, policies/triggers are recreated, seed inserts use `ON CONFLICT DO NOTHING` (or skip existing ids). Your edited settings, bookings and plans are kept.
- **After the automated tests / starting from a clean demo** -> run `cleanup-test-data.sql` in the SQL Editor: it removes the appointments, walk-in patients and services the test run created, restores Ana's profile and visit `m4`, and re-arms the future seeded pending requests (`m8`, `n6`, `o2`) with a fresh 2-hour hold so the approval demo works. It is safe to re-run before each demo (it resets those three requests again) and never touches real data.
- **Full reset** -> in SQL Editor run `truncate public.notifications, public.exercise_reports, public.exercise_completions, public.patient_exercises, public.appointments, public.consents, public.schedule_overrides, public.videos, public.services, public.patients, public.staff restart identity cascade; delete from public.clinic_settings; delete from public.profiles;` and then re-run `schema.sql`. Auth users stay; the seed script relinks them. (Delete test users under Authentication -> Users if you want a full reset.)
- **Sign-up:** self-registration through Supabase Auth (e-mail + password + `full_name`, `phone`, `consent` in user metadata) creates the patient row automatically. In the app the register form on the patient tab calls `POST /auth/v1/signup` with that metadata and then shows a "check your e-mail for the confirmation link" notice; the account can sign in after clicking the link (or immediately if e-mail confirmation is disabled / auto-confirmed). Registering an e-mail that already exists in `staff` or `patients` never creates a duplicate row.

## How `index.html` uses the backend

- **Boot:** on load the page calls `public_bootstrap()` (anon, publishable key only, 6 s timeout). If it returns `cloudReady: true` the page enters cloud mode; if Supabase is unreachable or anything looks wrong it silently stays on the built-in offline prototype (local mode). `index.html?local=1` always forces local mode.
- **Auth:** Supabase Auth REST with the publishable key — `POST /auth/v1/token?grant_type=password`, `POST /auth/v1/token?grant_type=refresh_token` (access tokens refreshed ~30 s before expiry, also after a `401`), `POST /auth/v1/logout`, `POST /auth/v1/signup`. The session is kept in `localStorage` under `physiocare-cloud-session-v1` (separate from the local prototype's `physiocare-db-v3` / `physiocare-session-v3`, which are never written in cloud mode). The role tab on the sign-in screen (Patient / Clinic staff) must match the role returned by the snapshot; a mismatch signs the session out and explains why.
- **Reads:** every screen is rendered from one `get_clinic_state()` snapshot, re-fetched after each action and every 30 s (skipped while a modal is open, an input is focused or the tab is hidden). The page re-renders only when the snapshot JSON changed.
- **Writes:** every mutating control calls its RPC (`book_appointment`, `approve_appointment`, `reject_appointment`, `cancel_appointment`, `reschedule_appointment`, `confirm_attendance`, `complete_appointment`, `miss_appointment`, `send_manual_reminder`, `mark_notifications_read`, `save_my_profile`, `save_clinical_notes`, `reassign_patient`, `save_clinic_settings`, `save_scheduling_rules`, `save_reminder_settings`, `save_schedule_override`, `reset_schedule_override`, `save_service`, `set_service_active`, `save_video`, `delete_video`, `assign_exercise`, `update_exercise`, `archive_exercise`, `remove_exercise`, `complete_exercise`, `send_exercise_report`, `book_walkin`, `run_clinic_automations`). Errors from the server are shown as toasts with the server's wording, then the snapshot is reloaded so the UI never drifts from the database.
- **What differs in cloud mode:** the demo clock / "Reset demo data" card is hidden (holds expire on real time, reminders run via the RPCs and `pg_cron`); the login card, privacy notice and settings texts describe cloud storage; the profile e-mail field is read-only (it is the sign-in e-mail).
- **Not implemented as cloud features yet:** real e-mail/SMS delivery, file upload for videos (URL links are saved; uploaded files stay in the browser session), and deleting patients/appointments/services (archive/cancel instead).

## Verification already done

- **Schema (local):** executed against a real PostgreSQL engine (PGlite/Postgres 17 WASM) with a mocked `auth.users`/`auth.uid()` and the `anon`/`authenticated` roles, covering 396 assertions: sign-up trigger (including the Supabase Admin API insert-then-flag flow), RLS scoping per role, snapshot shape per role, capacity lock at the last bed, 3-pending limit, hold expiry, approve/reject/cancel/complete/miss flows, reschedule rules, walk-in/phone bookings, assigned-therapist-only notes and prescribing, admin-only services/settings/reassign, video delete guards, service deactivation guard, reminder creation + dedupe, schedule override conflict checks, on-duty caps, table/function grants, direct-write denial, and a full schema re-run on a populated database. `seed-demo-users.mjs` was exercised against a local mock of the Supabase Admin + REST endpoints (create, idempotent re-run, password refresh, stray-row cleanup, missing-schema and bad-key messages). `cleanup-test-data.sql` is covered by a PGlite test that simulates test residue and checks the restored seed state (18 assertions).
- **Front end (live, against this Supabase project):** the assembled `index.html` was driven in headless Chrome through a 97-check end-to-end run in cloud mode — sign-in errors and role mismatch, registration notice for an existing e-mail, all three roles (demo one-click and email/password), patient booking + 2-hour hold, approve/reject, walk-in for existing and new patients (consent enforced), staff and patient reschedule, manual reminder, complete, missed, mark-all-read, reminder check, video add/edit/assign/edit plan, patient exercise check-in + progress report, attendance confirm, admin clinic profile / scheduling rules / reminder settings / schedule override + reset / service add + deactivate guard + reactivate / patient reassignment, archive + remove plan, delete video, session restore after reload, logout, plus direct API checks that patients cannot read other patients or change settings. Local mode was re-checked with the existing 63- and 59-check suites, and the offline fallback (Supabase blocked) with an 8-check run — all passing with no console errors.
