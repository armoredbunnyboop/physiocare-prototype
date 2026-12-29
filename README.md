# PhysioCare — Clickable Prototype

A self-contained, offline-ready clickable prototype for a physical therapy clinic: a **patient portal**, a **therapist workspace**, and a **clinic admin / front-desk dashboard** in a single HTML file.

No build step, no frameworks, no CDN — open `index.html` in any modern browser. A Supabase backend (Postgres + Auth + RLS) is prepared in [`supabase/`](supabase/README.md); the current `index.html` still runs in local demo mode until the front end is wired to it.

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
- **Services & settings** (admin) — add/edit/deactivate services, clinic profile, beds and hold window, reminder automation, reminder log, and a demo clock ("Skip 2 hours") to test hold expiry and reminder runs.

## Running locally

Just double-click `index.html`, or serve it:

```powershell
npx serve .
```

## Cloud backend (Supabase)

The `supabase/` folder contains everything needed on the server side:

- **`supabase/schema.sql`** — tables, indexes, Row Level Security (read-only tables for the browser), server-side rules as `SECURITY DEFINER` RPCs (capacity per 30-minute block with an advisory lock, 2-hour pending holds + expiry, 3-pending limit, assigned-therapist-only notes and exercise prescribing, admin-only settings/services/reassignment, schedule-conflict checks, reminder automation), seeded demo clinic data and an optional `pg_cron` job.
- **`supabase/seed-demo-users.mjs`** — creates the 12 demo auth accounts (password `demo123`, pre-confirmed) and links them to the seeded rows. It reads the secret key from `SUPABASE_SERVICE_ROLE_KEY`; the key never goes into `index.html`.
- **`supabase/README.md`** — step-by-step setup (SQL Editor, seed, verification script), security model and troubleshooting.

Project URL: `https://vmmdfqcwibdciuvjzour.supabase.co` · publishable key (safe in the browser): `sb_publishable_zSeNkFB2a9kzL4zYRcnnNA_UM7BPWXd`.

The same demo logins work in the cloud once the schema and seed are applied: `ana@example.com` (patient), `maya@physiocare.demo` / `leo@physiocare.demo` (therapists), `admin@physiocare.demo` (admin) — password `demo123`.

## Deploying to Vercel

```powershell
npx vercel --prod
```

`index.html` is the site entry point — no build settings required.

## Data & privacy notes

- The current `index.html` is still the **offline front-end prototype**. In local mode all data lives in the visitor's browser (`localStorage`, keys `physiocare-db-v3` / `physiocare-session-v3`); nothing is sent to a server or shared between users. Once the cloud wiring lands, the same file will talk to Supabase using the publishable key only, with the offline local mode kept as a fallback.
- Use **Reset demo data** in Admin → Settings to restore the seeded clinic.
- Consent language references the Philippine Data Privacy Act of 2012 (RA 10173).
- Not for real clinical use.
