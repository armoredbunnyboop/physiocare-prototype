# PhysioCare — Clickable Prototype

A self-contained, offline-ready clickable prototype for a physical therapy clinic: a **patient portal**, a **therapist workspace**, and a **clinic admin / front-desk dashboard** in a single HTML file.

No build step, no frameworks, no CDN — open `index.html` in any modern browser. It is wired to a Supabase backend (Postgres + Auth + RLS, see [`supabase/`](supabase/README.md)): when the backend is reachable it runs in **cloud mode** (real shared data, Supabase Auth logins); when it is offline or the backend cannot be reached it falls back to the untouched **local demo mode** that keeps everything in the browser. Add `?local=1` to the URL to force local mode.

## Live demo

Once deployed to Vercel: **https://physiocare-prototype.vercel.app**

## Demo accounts

All demo accounts use the password `demo123`. On the sign-in screen you can also use the **one-click demo accounts** buttons.

| Role | Name | Email |
| --- | --- | --- |
| Patient | Ana Cruz | `ana@example.com` |
| Therapist | Dr. Maya Reyes | `maya@physiocare.demo` |
| Therapist | Dr. Leo Santos | `leo@physiocare.demo` |
| Clinic admin / front desk | Clara Domingo | `admin@physiocare.demo` |

## What's inside

### Patient portal
- **Dashboard** — next appointment, reminders, today's home exercises, care team summary.
- **Book appointment** — choose a service, pick a date, see live slot availability computed from the clinic's 3 treatment beds, accept the RA 10173 data-privacy consent, and submit a request that holds a bed for 2 hours.
- **My appointments** — upcoming / pending / history tabs, confirm attendance, reschedule, or cancel; pending holds show a live countdown and expire automatically.
- **My exercise tutorials** — therapist-prescribed animated exercise demos with reps, frequency, check-ins, and a progress report box for the patient.
- **Services & profile** — treatment catalogue with preparation notes, plus editable contact details and consent status.

### Therapist / admin workspace
- **Dashboard** — today's schedule by time slot with bed occupancy, pending approvals with hold countdowns, reminder log, upcoming closures, and recent patient reports.
- **Calendar & schedules** — per-day opening hours, closures, half-days, and staffing; changes that would double-book a bed or strand an appointment are blocked.
- **Appointments** — filter by status/date/search, approve or reject pending requests, complete / mark missed, reschedule, book walk-ins and phone bookings.
- **Patients** — searchable patient list and full chart (demographics, appointment history, treatment notes, home exercise program).
- **Exercise tutorials** — video library with animated offline demos; assign, edit, or archive plans. **Only a patient's assigned therapist can prescribe or modify exercises.**
- **Services & settings** (admin) — add/edit/deactivate services, clinic profile, beds and hold window, reminder settings and reminder log. The demo clock ("Skip 2 hours") and "Reset demo data" only appear in offline local mode; in cloud mode holds and reminders run on real time.

## Running locally

Just double-click `index.html`, or serve it:

```powershell
npx serve .
```

The page loads in **cloud mode** when the Supabase backend responds, and falls back to **local mode** within a few seconds when it is offline or blocked. To force the offline prototype, open `index.html?local=1`.

| | Cloud mode (default online) | Local mode (offline fallback or `?local=1`) |
| --- | --- | --- |
| Data | Shared clinic database in Supabase | This browser only (`localStorage`) |
| Sign-in | Supabase Auth (demo accounts below, or self-registration) | Built-in demo accounts, no network |
| Refreshing | Live snapshot, refreshed after every action and every 30 s | Saved on every action |
| Demo clock / Reset demo data | Hidden | Available in Admin → Settings |

## Cloud backend (Supabase)

The `supabase/` folder contains everything needed on the server side:

- **`supabase/schema.sql`** — tables, indexes, Row Level Security (read-only tables for the browser), server-side rules as `SECURITY DEFINER` RPCs (capacity per 30-minute block with an advisory lock, 2-hour pending holds + expiry, 3-pending limit, assigned-therapist-only notes and exercise prescribing, admin-only settings/services/reassignment, schedule-conflict checks, reminder automation), seeded demo clinic data and an optional `pg_cron` job.
- **`supabase/seed-demo-users.mjs`** — creates the 12 demo auth accounts (password `demo123`, pre-confirmed) and links them to the seeded rows. It reads the secret key from `SUPABASE_SERVICE_ROLE_KEY`; the key never goes into `index.html`.
- **`supabase/cleanup-test-data.sql`** — optional SQL Editor script that removes the rows created by the automated end-to-end tests and restores the seeded demo rows (including a fresh 2-hour hold on the seeded pending requests).
- **`supabase/README.md`** — step-by-step setup (SQL Editor, seed, verification script), security model and troubleshooting.

Project URL: `https://vmmdfqcwibdciuvjzour.supabase.co` · publishable key (safe in the browser): `sb_publishable_zSeNkFB2a9kzL4zYRcnnNA_UM7BPWXd`.

The same demo logins work in the cloud once the schema and seed are applied: `ana@example.com` (patient), `maya@physiocare.demo` / `leo@physiocare.demo` (therapists), `admin@physiocare.demo` (admin) — password `demo123`.

How the front end uses it (all inside `index.html`, no other build step):

- **Publishable key only.** The browser never sees a secret / `service_role` key. Access control is enforced by RLS and by the `SECURITY DEFINER` RPCs (each checks the caller's role and ownership from `auth.uid()`).
- **Auth** goes through Supabase Auth (password sign-in, token refresh, sign-out, self-registration with a confirmation e-mail). Staff accounts sign in under the **Clinic staff** tab; patients under the **Patient** tab.
- **Reads** come from a single `get_clinic_state` RPC after sign-in and after every action; the page also re-checks every 30 seconds and re-renders only when the snapshot changed. Patients receive only their own records (other patients' active bookings are anonymised `busy-*` blocks used for bed availability).
- **Writes** are RPC calls (`book_appointment`, `approve_appointment`, `book_walkin`, `save_service`, `assign_exercise`, …). If the server rejects an action the UI shows the server's message and reloads the latest snapshot.
- **Offline** — if `public_bootstrap` is unreachable at start-up (or returns anything unexpected) the page stays on the original local prototype without touching cloud data.

## Deploying to Vercel

```powershell
npx vercel --prod
```

`index.html` is the site entry point — no build settings required.

## Data & privacy notes

- **Cloud mode:** clinic data lives in the Supabase project (Postgres with row-level security); the browser only stores the Auth session token in `localStorage` (`physiocare-cloud-session-v1`) and talks to Supabase with the publishable key. Patients can read only their own record, appointments, exercise plans and notifications.
- **Local mode** (offline fallback or `?local=1`): all data lives in the visitor's browser (`localStorage`, keys `physiocare-db-v3` / `physiocare-session-v3`); nothing is sent to a server or shared between users. Use **Reset demo data** in Admin → Settings (local mode only) to restore the seeded clinic.
- **Reminders** (e-mail/SMS) are logged with the chosen channel and shown in-app; no external e-mail or SMS is actually sent yet. Holds expire on real time in cloud mode.
- **Uploaded video files** stay in the browser session only (not uploaded to file storage); video links (URL) added by a therapist are saved in the cloud database.
- Consent language references the Philippine Data Privacy Act of 2012 (RA 10173).
- Not for real clinical use.
