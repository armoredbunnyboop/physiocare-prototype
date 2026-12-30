-- PhysioCare - remove residue left by the automated cloud end-to-end tests
-- and restore the seeded demo rows that the tests modified.
--
-- Where to run: Supabase Dashboard -> SQL Editor -> New query -> paste this
-- whole file -> Run. Uses elevated (owner) rights, no secret key needed here.
--
-- What it does:
--   * deletes test-created appointments (ids 'a-<uuid>'), test walk-in patients
--     (ids 'p-<uuid>') and test-created services (anything outside the 5 seeded
--     service ids), plus the notifications those tests produced;
--   * restores Ana Cruz's seeded profile (phone, address, emergency contact);
--   * restores the seeded visit m4 (tomorrow 9:00 AM, approved) and its reminder;
--   * resets the seeded pending requests m8, n6 and o2 to Pending with a fresh
--     2-hour hold so the staff "Pending approvals" demo works (only those whose
--     date is still in the future). Seeded requests for today's past slots
--     (t5, t7) stay Expired.
--
-- Real data is not touched: only ids in the test formats above are removed.
-- Can be run more than once; note that re-running it re-arms m8 / n6 / o2.

begin;

-- 1. Notifications produced by the tests (before deleting the rows they point at).
delete from public.notifications n
 where n.patient_id like 'p-%'
    or n.appointment_id like 'a-%'
    or n.type in ('report', 'manual')
    or (n.appointment_id = 'm4' and n.type <> 'day-before')
    or (n.appointment_id is not null
        and not exists (select 1 from public.appointments a where a.id = n.appointment_id));

-- 2. Test-created appointments (book_appointment / book_walkin use 'a-<uuid>' ids).
delete from public.appointments where id like 'a-%';

-- 3. Test-created walk-in patients ('p-<uuid>'); cascades their plans, reports,
--    completions, consents and notifications.
delete from public.patients where id like 'p-%';

-- 4. Test-created services (save_service uses 'svc-<uuid>'; the seed uses readable ids).
delete from public.services
 where id not in ('svc-stroke', 'svc-sports', 'svc-back', 'svc-surgery', 'svc-balance');

-- 5. Ana Cruz's seeded profile (the profile-save test changed these fields).
update public.patients
   set phone = '0917 555 0142',
       address = '12 Mabini St., Quezon City',
       emergency = 'Miguel Cruz (husband) · 0917 555 0199'
 where id = 'p1';

-- 6. Ana's seeded visit m4 (the tests confirmed and rescheduled it).
update public.appointments
   set date = public.clinic_today() + 1,
       start_min = 540,
       status = 'Approved',
       confirmed = true,
       expires_at = null,
       history = jsonb_build_array(
         jsonb_build_object('at', public.epoch_ms(created_at), 'text', 'Requested online'),
         jsonb_build_object('at', public.epoch_ms(created_at + interval '1 hour'), 'text', 'Approved by clinic staff')),
       updated_at = now()
 where id = 'm4';

update public.notifications n
   set body = 'Reminder: You have a physical therapy appointment tomorrow, ' || public.fmt_date_long(a.date)
              || ', at ' || public.fmt_time_min(a.start_min)
              || '. Please arrive 10 minutes early and wear comfortable clothing.'
  from public.appointments a
 where a.id = 'm4' and n.appointment_id = 'm4' and n.type = 'day-before';

-- 7. Re-arm the seeded pending requests that are still in the future.
with rearm as (
  select a.id
    from public.appointments a
   where a.id in ('m8', 'n6', 'o2')
     and a.status in ('Pending', 'Expired')
     and a.date > public.clinic_today()
), upd as (
  update public.appointments a
     set status = 'Pending',
         confirmed = false,
         expires_at = now() + make_interval(mins => (select hold_minutes from public.clinic_settings where id = 1)),
         history = jsonb_build_array(a.history -> 0),
         updated_at = now()
    from rearm r
   where a.id = r.id
  returning a.id
)
update public.notifications n
   set read = false
  from upd
 where n.appointment_id = upd.id and n.type = 'request';

-- The "request expired" notices for the re-armed requests are no longer accurate.
delete from public.notifications n
 using public.appointments a
 where a.id in ('m8', 'n6', 'o2') and a.status = 'Pending'
   and n.appointment_id = a.id and n.type = 'expired';

commit;

-- Quick check (optional): counts after cleanup should match the seed.
select
  (select count(*) from public.staff)      as staff,
  (select count(*) from public.patients)   as patients,
  (select count(*) from public.services)   as services,
  (select count(*) from public.videos)     as videos,
  (select count(*) from public.appointments) as appointments,
  (select count(*) from public.appointments where status = 'Pending') as pending;
