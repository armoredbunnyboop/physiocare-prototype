# PhysioCare — Clickable Prototype

A self-contained, offline-ready clickable prototype for a physical therapy clinic: a **patient portal**, a **therapist workspace**, and a **clinic admin / front-desk dashboard** in a single HTML file.

No build step, no frameworks, no CDN, no backend — open `index.html` in any modern browser.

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

## Deploying to Vercel

```powershell
npx vercel --prod
```

`index.html` is the site entry point — no build settings required.

## Data & privacy notes

- This is a **front-end prototype**. All data lives in the visitor's browser (`localStorage`, keys `physiocare-db-v3` / `physiocare-session-v3`); nothing is sent to a server or shared between users.
- Use **Reset demo data** in Admin → Settings to restore the seeded clinic.
- Consent language references the Philippine Data Privacy Act of 2012 (RA 10173).
- Not for real clinical use.
