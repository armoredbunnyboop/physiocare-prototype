-- =====================================================================
-- PhysioCare · Supabase schema, row-level security and server rules
-- =====================================================================
-- Run this whole file once in the Supabase dashboard: SQL Editor -> New query.
-- It is written to be safe to re-run: tables use IF NOT EXISTS, functions use
-- CREATE OR REPLACE, policies/triggers are recreated, and seed rows skip
-- anything that already exists.
--
-- Security model:
--   * The browser only holds the publishable/anon key. It never writes tables
--     directly. Every mutation goes through a SECURITY DEFINER function that
--     checks the caller's role and the clinic rules inside the database.
--   * Tables have RLS enabled, SELECT-only grants for authenticated users and
--     no direct INSERT/UPDATE/DELETE grants for anon or authenticated.
--   * capacity, 2-hour holds, assigned-therapist prescribing, admin-only
--     services/settings and patient ownership are all enforced here.
--
-- After running this file, run supabase/seed-demo-users.mjs with your
-- service_role key to create the demo login accounts (never commit that key).
-- =====================================================================

-- gen_random_uuid() is built into PostgreSQL 13+ (no extension needed).

-- ---------------------------------------------------------------------
-- 1. Tables
-- ---------------------------------------------------------------------

create table if not exists public.clinic_settings (
  id smallint primary key default 1 check (id = 1),
  clinic_name text not null default 'PhysioCare Clinic',
  tagline text not null default 'Physical therapy & home rehabilitation',
  address text not null default '',
  phone text not null default '',
  email text not null default '',
  open_time time not null default '08:00',
  close_time time not null default '17:00',
  beds integer not null default 3 check (beds between 1 and 6),
  hold_minutes integer not null default 120 check (hold_minutes between 15 and 480),
  timezone text not null default 'Asia/Manila',
  reminders jsonb not null default '{"dayBefore":true,"dayBeforeTime":"17:00","sameDay":true,"sameDayTime":"07:00","email":true,"sms":false}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.staff (
  id text primary key,
  user_id uuid unique references auth.users(id) on delete set null,
  name text not null,
  role text not null check (role in ('therapist', 'admin')),
  title text not null default '',
  specialty text not null default '',
  email text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists staff_email_lower_key on public.staff (lower(email));

create table if not exists public.patients (
  id text primary key,
  user_id uuid unique references auth.users(id) on delete set null,
  name text not null,
  email text not null default '',
  phone text not null default '',
  dob date,
  sex text not null default '',
  address text not null default '',
  emergency text not null default '',
  therapist_id text references public.staff(id) on delete set null,
  condition text not null default 'New patient — assessment pending',
  notes text not null default '',
  joined date not null default current_date,
  consent boolean not null default false,
  consent_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists patients_email_lower_key on public.patients (lower(email)) where email <> '';
create index if not exists patients_therapist_idx on public.patients (therapist_id);

-- How a signed-in auth user maps to a clinic role. Filled by the signup
-- trigger for patients and by the demo seed script for staff/demo patients.
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('patient', 'therapist', 'admin')),
  staff_id text,
  patient_id text,
  email text not null default '',
  created_at timestamptz not null default now(),
  check ((role = 'patient' and patient_id is not null) or (role in ('therapist', 'admin') and staff_id is not null))
);

create table if not exists public.services (
  id text primary key,
  name text not null,
  category text not null,
  duration integer not null check (duration in (30, 60, 90, 120)),
  icon text not null default 'activity',
  color text not null default 'blue',
  description text not null default '',
  prep text not null default '',
  active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists services_name_lower_key on public.services (lower(name));

create table if not exists public.videos (
  id text primary key,
  title text not null,
  category text not null default 'Lower limb',
  demo text not null default 'knee' check (demo in ('knee', 'shoulder', 'ankle', 'march', 'grip')),
  duration text not null default '0:08',
  url text not null default '',
  description text not null default '',
  instructions text not null default '',
  reps text not null default '',
  frequency text not null default '',
  storage_path text,
  created_by text references public.staff(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists videos_title_lower_key on public.videos (lower(title));

create table if not exists public.schedule_overrides (
  date date primary key,
  closed boolean not null default false,
  half_day text not null default '' check (half_day in ('', 'AM', 'PM')),
  open_time time not null,
  close_time time not null,
  therapists_on_duty integer not null default 3 check (therapists_on_duty between 0 and 6),
  reason text not null default '',
  updated_by text references public.staff(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists public.appointments (
  id text primary key,
  patient_id text not null references public.patients(id) on delete cascade,
  service_id text not null references public.services(id) on delete restrict,
  date date not null,
  start_min integer not null check (start_min >= 0 and start_min < 1440),
  duration integer not null check (duration in (30, 60, 90, 120)),
  status text not null check (status in ('Pending', 'Approved', 'Completed', 'Cancelled', 'Missed', 'Rejected', 'Expired')),
  source text not null default 'Online',
  confirmed boolean not null default false,
  created_at timestamptz not null default now(),
  expires_at timestamptz,
  history jsonb not null default '[]'::jsonb,
  note text not null default '',
  updated_at timestamptz not null default now()
);
create index if not exists appointments_date_active_idx on public.appointments (date) where status in ('Pending', 'Approved');
create index if not exists appointments_patient_date_idx on public.appointments (patient_id, date);
create index if not exists appointments_pending_expiry_idx on public.appointments (expires_at) where status = 'Pending';

create table if not exists public.patient_exercises (
  id text primary key,
  patient_id text not null references public.patients(id) on delete cascade,
  video_id text references public.videos(id) on delete set null,
  name text not null,
  instructions text not null,
  reps text not null,
  frequency text not null,
  notes text not null default '',
  assigned_by text references public.staff(id) on delete set null,
  assigned_at timestamptz not null default now(),
  status text not null default 'active' check (status in ('active', 'archived')),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists patient_exercises_patient_idx on public.patient_exercises (patient_id);
create index if not exists patient_exercises_video_idx on public.patient_exercises (video_id);

create table if not exists public.exercise_completions (
  patient_exercise_id text not null references public.patient_exercises(id) on delete cascade,
  completed_on date not null,
  created_at timestamptz not null default now(),
  primary key (patient_exercise_id, completed_on)
);

create table if not exists public.exercise_reports (
  id bigserial primary key,
  patient_exercise_id text not null references public.patient_exercises(id) on delete cascade,
  patient_id text not null references public.patients(id) on delete cascade,
  text text not null,
  created_at timestamptz not null default now()
);
create index if not exists exercise_reports_plan_idx on public.exercise_reports (patient_exercise_id, created_at);

create table if not exists public.notifications (
  id bigserial primary key,
  audience text not null check (audience in ('patient', 'staff')),
  patient_id text references public.patients(id) on delete cascade,
  appointment_id text references public.appointments(id) on delete set null,
  type text not null,
  channel text not null default 'In-app',
  title text not null,
  body text not null,
  created_at timestamptz not null default now(),
  read boolean not null default false
);
create index if not exists notifications_patient_idx on public.notifications (patient_id, created_at desc) where audience = 'patient';
create index if not exists notifications_staff_idx on public.notifications (created_at desc) where audience = 'staff';
-- A visit gets at most one automatic day-before and one same-day reminder.
create unique index if not exists notifications_auto_reminder_once
  on public.notifications (appointment_id, type)
  where appointment_id is not null and type in ('day-before', 'same-day');

create table if not exists public.consents (
  id bigserial primary key,
  user_id uuid references auth.users(id) on delete set null,
  patient_id text references public.patients(id) on delete cascade,
  version text not null default 'RA10173-v1',
  purpose text not null default 'Care delivery, scheduling and reminders',
  context text not null default 'patient-registration',
  granted_at timestamptz not null default now()
);
create index if not exists consents_patient_idx on public.consents (patient_id, granted_at desc);

-- ---------------------------------------------------------------------
-- 2. Generic helpers
-- ---------------------------------------------------------------------

create or replace function public.epoch_ms(p_ts timestamptz)
returns bigint language sql immutable as $$
  select case when p_ts is null then null else floor(extract(epoch from p_ts) * 1000)::bigint end
$$;

create or replace function public.fmt_time_min(p_min integer)
returns text language sql immutable as $$
  select to_char(timestamp '2000-01-01 00:00:00' + make_interval(mins => p_min), 'FMHH12:MI AM')
$$;

create or replace function public.clinic_now()
returns timestamp language sql stable security definer set search_path = public as $$
  select now() at time zone coalesce((select timezone from public.clinic_settings where id = 1), 'Asia/Manila')
$$;

create or replace function public.clinic_today()
returns date language sql stable security definer set search_path = public as $$
  select public.clinic_now()::date
$$;

create or replace function public.clinic_minute()
returns integer language sql stable security definer set search_path = public as $$
  select floor(extract(epoch from public.clinic_now()::time) / 60)::integer
$$;

create or replace function public.fmt_date_short(p_date date)
returns text language sql stable as $$
  select case
    when extract(year from p_date) = extract(year from public.clinic_today())
      then to_char(p_date, 'Dy, Mon FMDD')
    else to_char(p_date, 'Dy, Mon FMDD, YYYY')
  end
$$;

create or replace function public.fmt_date_long(p_date date)
returns text language sql immutable as $$
  select trim(to_char(p_date, 'FMDay, FMMonth FMDD'))
$$;

create or replace function public.fmt_hold(p_minutes integer)
returns text language sql immutable as $$
  select case
    when p_minutes >= 60 and p_minutes % 60 = 0 then (p_minutes / 60) || ' hour' || case when p_minutes > 60 then 's' else '' end
    else p_minutes || ' minutes'
  end
$$;

create or replace function public.clinic_channels(p_rem jsonb)
returns text language sql immutable as $$
  select coalesce(nullif(concat_ws(' + ',
    case when coalesce((p_rem->>'email')::boolean, false) then 'Email' end,
    case when coalesce((p_rem->>'sms')::boolean, false) then 'SMS' end
  ), ''), 'In-app')
$$;

create or replace function public.channels_text()
returns text language sql stable security definer set search_path = public as $$
  select public.clinic_channels(coalesce((select reminders from public.clinic_settings where id = 1), '{}'::jsonb))
$$;

-- ---------------------------------------------------------------------
-- 3. Role helpers (SECURITY DEFINER so RLS policies do not recurse)
-- ---------------------------------------------------------------------

create or replace function public.current_staff_id()
returns text language sql stable security definer set search_path = public as $$
  select p.staff_id
  from public.profiles p
  join public.staff s on s.id = p.staff_id and s.role = p.role and s.active
  where p.id = auth.uid() and p.role in ('therapist', 'admin')
$$;

create or replace function public.current_patient_id()
returns text language sql stable security definer set search_path = public as $$
  select p.patient_id
  from public.profiles p
  join public.patients pt on pt.id = p.patient_id and pt.user_id = auth.uid()
  where p.id = auth.uid() and p.role = 'patient'
$$;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.profiles p
    join public.staff s on s.id = p.staff_id and s.role = 'admin' and s.active
    where p.id = auth.uid() and p.role = 'admin'
  )
$$;

create or replace function public.is_therapist()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.profiles p
    join public.staff s on s.id = p.staff_id and s.role = 'therapist' and s.active
    where p.id = auth.uid() and p.role = 'therapist'
  )
$$;

create or replace function public.is_staff()
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or public.is_therapist()
$$;

-- ---------------------------------------------------------------------
-- 4. Signup trigger: new auth users become patients automatically
-- ---------------------------------------------------------------------
-- Accounts flagged in app_metadata.physiocare_provisioned are created by the
-- trusted seed script (staff + seeded demo patients); they are linked by that
-- script and skipped here. app_metadata can only be set with the service_role
-- key, never by a browser signing up.
--
-- Note: Supabase Auth (GoTrue) writes app_metadata with a follow-up UPDATE,
-- not in the INSERT, so the flag is NOT visible on INSERT for accounts
-- created through the Admin API. Those accounts always use an e-mail that
-- already exists in staff / patients (the seeded demo rows); the checks
-- below skip them instead of hitting the unique e-mail index. A normal
-- self-sign-up is never auto-linked to an existing clinic record, even if
-- the e-mail matches (that would let anyone claim someone else's chart).

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text;
  v_phone text;
  v_consent boolean;
  v_therapist text;
  v_pid text;
  v_email text := lower(trim(coalesce(new.email, '')));
begin
  if coalesce((new.raw_app_meta_data->>'physiocare_provisioned')::boolean, false) then
    return new;
  end if;

  if exists (select 1 from public.profiles where id = new.id) then
    return new;
  end if;

  if v_email <> '' and (
       exists (select 1 from public.staff where lower(email) = v_email)
       or exists (select 1 from public.patients where lower(email) = v_email)
     ) then
    return new;
  end if;

  v_name := trim(coalesce(nullif(new.raw_user_meta_data->>'full_name', ''), split_part(coalesce(new.email, 'Patient'), '@', 1)));
  if length(v_name) < 2 then v_name := 'Patient'; end if;
  v_phone := left(coalesce(new.raw_user_meta_data->>'phone', ''), 60);
  v_consent := coalesce((new.raw_user_meta_data->>'consent')::boolean, false);

  select s.id into v_therapist
  from public.staff s
  where s.role = 'therapist' and s.active
  order by (select count(*) from public.patients p where p.therapist_id = s.id) asc, s.id
  limit 1;

  v_pid := 'p-' || replace(gen_random_uuid()::text, '-', '');

  insert into public.patients (id, user_id, name, email, phone, therapist_id, condition, joined, consent, consent_at)
  values (v_pid, new.id, v_name, lower(coalesce(new.email, '')), v_phone, v_therapist,
          'New patient — assessment pending', public.clinic_today(), v_consent,
          case when v_consent then now() else null end);

  insert into public.profiles (id, role, patient_id, email)
  values (new.id, 'patient', v_pid, lower(coalesce(new.email, '')));

  if v_consent then
    insert into public.consents (user_id, patient_id, context) values (new.id, v_pid, 'patient-registration');
  end if;

  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Keep updated_at fresh on mutable tables.
create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

do $$
declare t text;
begin
  foreach t in array array['clinic_settings','staff','patients','services','videos','appointments','patient_exercises'] loop
    execute format('drop trigger if exists trg_touch_%1$s on public.%1$I', t);
    execute format('create trigger trg_touch_%1$s before update on public.%1$I for each row execute function public.touch_updated_at()', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 5. Scheduling & capacity engine (mirrors the UI rules, server-side)
-- ---------------------------------------------------------------------

-- Effective schedule for one date: clinic default merged with an optional override.
create or replace function public.sched_for(p_date date)
returns table (closed boolean, half_day text, open_min integer, close_min integer,
               w_open integer, w_close integer, cap integer, on_duty integer,
               reason text, open_text text, close_text text)
language plpgsql stable security definer set search_path = public as $$
declare
  s public.clinic_settings%rowtype;
  o public.schedule_overrides%rowtype;
  v_has_override boolean := false;
  v_open integer; v_close integer;
  v_wopen integer; v_wclose integer;
  v_half text := '';
  v_closed boolean := false;
  v_onduty integer;
begin
  select * into s from public.clinic_settings where id = 1;
  select * into o from public.schedule_overrides where date = p_date;
  v_has_override := found;

  v_open := extract(hour from s.open_time)::integer * 60 + extract(minute from s.open_time)::integer;
  v_close := extract(hour from s.close_time)::integer * 60 + extract(minute from s.close_time)::integer;
  v_onduty := s.beds;

  if v_has_override then
    v_closed := coalesce(o.closed, false);
    v_half := coalesce(o.half_day, '');
    v_open := extract(hour from coalesce(o.open_time, s.open_time))::integer * 60 + extract(minute from coalesce(o.open_time, s.open_time))::integer;
    v_close := extract(hour from coalesce(o.close_time, s.close_time))::integer * 60 + extract(minute from coalesce(o.close_time, s.close_time))::integer;
    v_onduty := coalesce(o.therapists_on_duty, s.beds);
  end if;

  v_wopen := v_open;
  v_wclose := v_close;
  if v_half = 'AM' then v_wclose := least(v_close, 720); end if;
  if v_half = 'PM' then v_wopen := greatest(v_open, 780); end if;

  closed := v_closed;
  half_day := v_half;
  open_min := v_open;
  close_min := v_close;
  w_open := v_wopen;
  w_close := v_wclose;
  on_duty := v_onduty;
  cap := case when v_closed then 0 else greatest(0, least(s.beds, v_onduty)) end;
  reason := case when v_has_override then coalesce(o.reason, '') else '' end;
  open_text := lpad((v_open / 60)::text, 2, '0') || ':' || lpad((v_open % 60)::text, 2, '0');
  close_text := lpad((v_close / 60)::text, 2, '0') || ':' || lpad((v_close % 60)::text, 2, '0');
  return next;
end;
$$;

create or replace function public.hhmm_to_min(p_text text, p_default text)
returns integer language sql immutable as $$
  select case
    when coalesce(p_text, '') ~ '^[0-9]{1,2}:[0-9]{2}$'
      then split_part(p_text, ':', 1)::integer * 60 + split_part(p_text, ':', 2)::integer
    else split_part(p_default, ':', 1)::integer * 60 + split_part(p_default, ':', 2)::integer
  end
$$;

-- Appointments that currently occupy a bed: approved visits plus live holds.
create or replace function public.used_at(p_date date, p_minute integer, p_exclude text default null)
returns integer language sql stable security definer set search_path = public as $$
  select count(*)::integer
  from public.appointments a
  where a.date = p_date
    and a.id <> coalesce(p_exclude, '')
    and (a.status = 'Approved' or (a.status = 'Pending' and (a.expires_at is null or a.expires_at > now())))
    and a.start_min <= p_minute
    and p_minute < a.start_min + a.duration
$$;

create or replace function public.has_patient_overlap(
  p_patient_id text, p_date date, p_start integer, p_duration integer,
  p_exclude text default null, p_only_approved boolean default false
) returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.appointments a
    where a.patient_id = p_patient_id
      and a.date = p_date
      and a.id <> coalesce(p_exclude, '')
      and (
        a.status = 'Approved'
        or (not p_only_approved and a.status = 'Pending' and (a.expires_at is null or a.expires_at > now()))
      )
      and p_start < a.start_min + a.duration
      and a.start_min < p_start + p_duration
  )
$$;

-- Free beds across every 30-minute block of a session. Mirrors freeFor() in the UI.
create or replace function public.free_for(
  p_date date, p_start integer, p_duration integer,
  p_exclude text default null, p_ignore_past boolean default false
) returns integer language plpgsql stable security definer set search_path = public as $$
declare
  sc record;
  v_free integer;
  v_m integer;
begin
  if p_date is null or p_start is null or p_duration is null then return 0; end if;
  select * into sc from public.sched_for(p_date);
  if sc.closed then return 0; end if;
  if p_start < sc.w_open or p_start + p_duration > sc.w_close then return 0; end if;
  if not p_ignore_past then
    if p_date < public.clinic_today() then return 0; end if;
    if p_date = public.clinic_today() and p_start <= public.clinic_minute() then return 0; end if;
  end if;
  v_free := sc.cap;
  v_m := p_start;
  while v_m < p_start + p_duration loop
    v_free := least(v_free, sc.cap - public.used_at(p_date, v_m, p_exclude));
    v_m := v_m + 30;
  end loop;
  return greatest(0, v_free);
end;
$$;

-- Returns a human message when a proposed schedule/rules change would clash
-- with active bookings, or null when it is safe.
create or replace function public.conflict_for_day(
  p_date date, p_closed boolean, p_half text, p_open time, p_close time,
  p_beds integer, p_on_duty integer default null
) returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_open integer := extract(hour from p_open)::integer * 60 + extract(minute from p_open)::integer;
  v_close integer := extract(hour from p_close)::integer * 60 + extract(minute from p_close)::integer;
  v_wopen integer; v_wclose integer;
  v_onduty integer := coalesce(p_on_duty, p_beds);
  v_cap integer;
  v_count integer;
  r record;
  v_u integer;
  v_m integer;
begin
  v_wopen := v_open;
  v_wclose := v_close;
  if p_half = 'AM' then v_wclose := least(v_close, 720); end if;
  if p_half = 'PM' then v_wopen := greatest(v_open, 780); end if;
  v_cap := case when coalesce(p_closed, false) then 0 else greatest(0, least(p_beds, v_onduty)) end;

  select count(*) into v_count
  from public.appointments a
  where a.date = p_date
    and (a.status = 'Approved' or (a.status = 'Pending' and (a.expires_at is null or a.expires_at > now())));

  if v_count = 0 then return null; end if;

  if coalesce(p_closed, false) then
    return 'This date still has ' || v_count || ' active appointment' || case when v_count > 1 then 's' else '' end
      || '. Reschedule or cancel ' || case when v_count > 1 then 'them' else 'it' end || ' before closing the clinic.';
  end if;

  for r in
    select a.id, a.start_min, a.duration, p.name as patient_name
    from public.appointments a
    left join public.patients p on p.id = a.patient_id
    where a.date = p_date
      and (a.status = 'Approved' or (a.status = 'Pending' and (a.expires_at is null or a.expires_at > now())))
    order by a.start_min
  loop
    if r.start_min < v_wopen or r.start_min + r.duration > v_wclose then
      return coalesce(r.patient_name, 'A patient') || '''s ' || public.fmt_time_min(r.start_min) || ' – ' || public.fmt_time_min(r.start_min + r.duration)
        || ' appointment falls outside the new clinic hours (' || public.fmt_time_min(v_wopen) || ' – ' || public.fmt_time_min(v_wclose) || '). Reschedule it first.';
    end if;
    v_m := r.start_min;
    while v_m < r.start_min + r.duration loop
      v_u := public.used_at(p_date, v_m, null);
      if v_u > v_cap then
        return v_u || ' appointments overlap at ' || public.fmt_time_min(v_m) || ', but the new capacity would only be '
          || v_cap || ' bed' || case when v_cap = 1 then '' else 's' end || '. Reschedule or cancel first.';
      end if;
      v_m := v_m + 30;
    end loop;
  end loop;
  return null;
end;
$$;

-- Release pending requests whose hold has elapsed, notifying each patient.
create or replace function public.expire_holds()
returns integer language plpgsql security definer set search_path = public as $$
declare
  r record;
  v_n integer := 0;
begin
  for r in
    select a.id, a.patient_id, a.date, a.start_min, s.name as service_name
    from public.appointments a
    join public.services s on s.id = a.service_id
    where a.status = 'Pending' and a.expires_at is not null and a.expires_at <= now()
    for update of a skip locked
  loop
    update public.appointments
       set status = 'Expired',
           history = history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Request expired — the held slot was released')),
           updated_at = now()
     where id = r.id;

    insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
    values ('patient', r.patient_id, r.id, 'expired', 'In-app', 'Appointment request expired',
            'Your request for ' || r.service_name || ' on ' || public.fmt_date_short(r.date) || ' at ' || public.fmt_time_min(r.start_min)
            || ' was not approved within the hold window, so the slot was released. Please book another time.');
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- Expire holds and create due automatic reminders. Called by RPCs, the UI
-- poller, and the pg_cron job below. Returns counts for the caller.
create or replace function public.run_clinic_automations()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_now timestamp := public.clinic_now();
  v_today date := public.clinic_now()::date;
  v_rem jsonb;
  v_channel text;
  v_expired integer := 0;
  v_reminders integer := 0;
  r record;
  v_days integer;
  v_type text;
  v_when text;
  v_title text;
begin
  perform pg_advisory_xact_lock(hashtextextended('physiocare:automations', 0));
  v_expired := public.expire_holds();

  select reminders into v_rem from public.clinic_settings where id = 1;
  v_channel := public.clinic_channels(v_rem);

  for r in
    select a.id, a.patient_id, a.date, a.start_min
    from public.appointments a
    where a.status = 'Approved'
      and (a.date + make_interval(mins => a.start_min)) > v_now
      and not exists (
        select 1 from public.notifications n
        where n.appointment_id = a.id and n.type in ('day-before', 'same-day')
      )
    order by a.date, a.start_min
  loop
    v_days := r.date - v_today;
    v_type := null;

    if v_days <= 0 then
      if coalesce((v_rem->>'sameDay')::boolean, false)
         and v_now >= (r.date + make_interval(mins => public.hhmm_to_min(v_rem->>'sameDayTime', '07:00'))) then
        v_type := 'same-day';
      end if;
    else
      if coalesce((v_rem->>'dayBefore')::boolean, false)
         and v_now >= ((r.date - 1) + make_interval(mins => public.hhmm_to_min(v_rem->>'dayBeforeTime', '17:00'))) then
        v_type := 'day-before';
      end if;
    end if;

    if v_type is null then continue; end if;

    if v_days <= 0 then
      v_when := 'today, ' || public.fmt_date_long(r.date);
      v_title := 'Appointment today';
    elsif v_days = 1 then
      v_when := 'tomorrow, ' || public.fmt_date_long(r.date);
      v_title := 'Appointment reminder — tomorrow';
    else
      v_when := 'on ' || public.fmt_date_long(r.date);
      v_title := 'Appointment reminder';
    end if;

    insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
    values ('patient', r.patient_id, r.id, v_type, v_channel, v_title,
            'Reminder: You have a physical therapy appointment ' || v_when || ' at ' || public.fmt_time_min(r.start_min)
            || '. Please arrive 10 minutes early and wear comfortable clothing.')
    on conflict (appointment_id, type) where appointment_id is not null and type in ('day-before', 'same-day') do nothing;

    if found then v_reminders := v_reminders + 1; end if;
  end loop;

  return jsonb_build_object('expired', v_expired, 'reminders', v_reminders);
end;
$$;

-- ---------------------------------------------------------------------
-- 6. Snapshot builders
-- ---------------------------------------------------------------------

create or replace function public.patient_json(p public.patients)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', p.id, 'name', p.name, 'email', p.email, 'phone', p.phone,
    'dob', coalesce(to_char(p.dob, 'YYYY-MM-DD'), ''), 'sex', p.sex, 'address', p.address,
    'emergency', p.emergency, 'therapistId', p.therapist_id, 'condition', p.condition, 'notes', p.notes,
    'joined', coalesce(to_char(p.joined, 'YYYY-MM-DD'), ''), 'consent', p.consent
  )
$$;

create or replace function public.appointment_json(a public.appointments)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', a.id, 'patientId', a.patient_id, 'serviceId', a.service_id,
    'date', to_char(a.date, 'YYYY-MM-DD'), 'start', a.start_min, 'duration', a.duration,
    'status', a.status, 'source', a.source, 'confirmed', a.confirmed,
    'createdAt', public.epoch_ms(a.created_at), 'expiresAt', public.epoch_ms(a.expires_at),
    'history', coalesce(a.history, '[]'::jsonb), 'note', a.note
  )
$$;

create or replace function public.plan_json(pe public.patient_exercises)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', pe.id, 'patientId', pe.patient_id, 'videoId', pe.video_id, 'name', pe.name,
    'instructions', pe.instructions, 'reps', pe.reps, 'frequency', pe.frequency, 'notes', pe.notes,
    'assignedBy', pe.assigned_by, 'assignedAt', public.epoch_ms(pe.assigned_at),
    'status', pe.status, 'archivedAt', public.epoch_ms(pe.archived_at),
    'completions', coalesce((
      select jsonb_agg(to_char(c.completed_on, 'YYYY-MM-DD') order by c.completed_on)
      from public.exercise_completions c where c.patient_exercise_id = pe.id
    ), '[]'::jsonb),
    'reports', coalesce((
      select jsonb_agg(jsonb_build_object('at', public.epoch_ms(r.created_at), 'text', r.text) order by r.created_at)
      from public.exercise_reports r where r.patient_exercise_id = pe.id
    ), '[]'::jsonb)
  )
$$;

-- Everything the signed-in client needs, shaped like the prototype's local
-- database. Patients receive only their own record, appointments, plans and
-- notifications, plus anonymised "busy" appointment placeholders so the
-- availability calendar can count other patients' holds without exposing them.
create or replace function public.get_clinic_state()
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_pid text;
  v_sid text;
  v_name text;
  v_email text;
  v_settings jsonb;
  v_staff jsonb;
  v_services jsonb;
  v_videos jsonb;
  v_schedules jsonb;
  v_patients jsonb := '[]'::jsonb;
  v_appointments jsonb := '[]'::jsonb;
  v_plans jsonb := '[]'::jsonb;
  v_notifications jsonb := '[]'::jsonb;
begin
  if v_uid is null then
    raise exception 'Not signed in.' using errcode = '42501';
  end if;

  perform public.expire_holds();

  select role into v_role from public.profiles where id = v_uid;
  if v_role is null then
    raise exception 'Your account is not linked to a clinic profile yet. Ask the clinic to finish setting up your access.' using errcode = '42501';
  end if;

  if v_role = 'patient' then
    v_pid := public.current_patient_id();
    if v_pid is null then
      raise exception 'Your patient record could not be found. Please contact the clinic.' using errcode = '42501';
    end if;
    select name, email into v_name, v_email from public.patients where id = v_pid;
  else
    v_sid := public.current_staff_id();
    if v_sid is null then
      raise exception 'Your staff profile is inactive or missing.' using errcode = '42501';
    end if;
    v_role := (select role from public.staff where id = v_sid);
    select name, email into v_name, v_email from public.staff where id = v_sid;
  end if;

  select jsonb_build_object(
    'clinicName', clinic_name, 'tagline', tagline, 'address', address, 'phone', phone, 'email', email,
    'open', to_char(open_time, 'HH24:MI'), 'close', to_char(close_time, 'HH24:MI'),
    'beds', beds, 'holdMinutes', hold_minutes, 'reminders', reminders
  ) into v_settings from public.clinic_settings where id = 1;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id, 'name', s.name, 'role', s.role, 'title', s.title, 'specialty', s.specialty, 'email', s.email
  ) order by s.id), '[]'::jsonb) into v_staff from public.staff s;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id, 'name', s.name, 'category', s.category, 'duration', s.duration, 'icon', s.icon,
    'color', s.color, 'description', s.description, 'prep', s.prep, 'active', s.active
  ) order by s.sort_order, s.created_at, s.id), '[]'::jsonb) into v_services from public.services s;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', v.id, 'title', v.title, 'category', v.category, 'demo', v.demo, 'duration', v.duration,
    'url', coalesce(v.url, ''), 'description', v.description, 'instructions', v.instructions,
    'reps', v.reps, 'frequency', v.frequency, 'createdAt', public.epoch_ms(v.created_at)
  ) order by v.created_at, v.id), '[]'::jsonb) into v_videos from public.videos v;

  select coalesce(jsonb_object_agg(to_char(o.date, 'YYYY-MM-DD'), jsonb_build_object(
    'closed', o.closed, 'halfDay', o.half_day, 'open', to_char(o.open_time, 'HH24:MI'),
    'close', to_char(o.close_time, 'HH24:MI'), 'therapistsOnDuty', o.therapists_on_duty,
    'reason', o.reason, 'isOverride', true
  )), '{}'::jsonb) into v_schedules from public.schedule_overrides o;

  if v_role = 'patient' then
    select jsonb_build_array(public.patient_json(p)) into v_patients from public.patients p where p.id = v_pid;

    select coalesce(jsonb_agg(x.j order by x.ord_date, x.ord_start, x.ord_id), '[]'::jsonb) into v_appointments
    from (
      select public.appointment_json(a) as j, a.date as ord_date, a.start_min as ord_start, a.id as ord_id
      from public.appointments a where a.patient_id = v_pid
      union all
      select jsonb_build_object(
        'id', 'busy-' || substr(md5(a.id), 1, 12), 'patientId', null, 'serviceId', null,
        'date', to_char(a.date, 'YYYY-MM-DD'), 'start', a.start_min, 'duration', a.duration,
        'status', a.status, 'source', '', 'confirmed', false,
        'createdAt', public.epoch_ms(a.created_at), 'expiresAt', public.epoch_ms(a.expires_at),
        'history', '[]'::jsonb, 'note', ''
      ) as j, a.date, a.start_min, 'busy-' || substr(md5(a.id), 1, 12) as ord_id
      from public.appointments a
      where a.patient_id <> v_pid
        and (a.status = 'Approved' or (a.status = 'Pending' and (a.expires_at is null or a.expires_at > now())))
    ) x;

    select coalesce(jsonb_agg(public.plan_json(pe) order by pe.assigned_at desc, pe.id), '[]'::jsonb) into v_plans
    from public.patient_exercises pe where pe.patient_id = v_pid;

    select coalesce(jsonb_agg(jsonb_build_object(
      'id', n.id::text, 'audience', n.audience, 'patientId', n.patient_id, 'appointmentId', n.appointment_id,
      'type', n.type, 'channel', n.channel, 'title', n.title, 'body', n.body,
      'createdAt', public.epoch_ms(n.created_at), 'read', n.read
    ) order by n.created_at desc, n.id desc), '[]'::jsonb) into v_notifications
    from (select * from public.notifications where audience = 'patient' and patient_id = v_pid order by created_at desc, id desc limit 160) n;
  else
    select coalesce(jsonb_agg(public.patient_json(p) order by p.joined, p.id), '[]'::jsonb) into v_patients from public.patients p;
    select coalesce(jsonb_agg(public.appointment_json(a) order by a.date, a.start_min, a.id), '[]'::jsonb) into v_appointments from public.appointments a;
    select coalesce(jsonb_agg(public.plan_json(pe) order by pe.assigned_at desc, pe.id), '[]'::jsonb) into v_plans from public.patient_exercises pe;
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', n.id::text, 'audience', n.audience, 'patientId', n.patient_id, 'appointmentId', n.appointment_id,
      'type', n.type, 'channel', n.channel, 'title', n.title, 'body', n.body,
      'createdAt', public.epoch_ms(n.created_at), 'read', n.read
    ) order by n.created_at desc, n.id desc), '[]'::jsonb) into v_notifications
    from (select * from public.notifications where audience = 'staff' order by created_at desc, id desc limit 160) n;
  end if;

  return jsonb_build_object(
    'meta', jsonb_build_object('version', 3, 'createdAt', public.epoch_ms((select updated_at from public.clinic_settings where id = 1)), 'offsetMs', 0, 'cloud', true),
    'me', jsonb_build_object('role', v_role, 'kind', case when v_role = 'patient' then 'patient' else 'staff' end,
                              'staffId', v_sid, 'patientId', v_pid, 'name', v_name, 'email', v_email),
    'settings', v_settings, 'staff', v_staff, 'patients', v_patients, 'services', v_services, 'videos', v_videos,
    'appointments', v_appointments, 'patientExercises', v_plans, 'schedules', v_schedules,
    'notifications', v_notifications, 'activity', '[]'::jsonb
  );
end;
$$;

-- Anonymous, read-only bootstrap used by the login screen to detect whether
-- the cloud backend is ready and which demo logins can be offered.
create or replace function public.public_bootstrap()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'cloudReady', true,
    'clinicName', coalesce((select clinic_name from public.clinic_settings where id = 1), 'PhysioCare Clinic'),
    'tagline', coalesce((select tagline from public.clinic_settings where id = 1), ''),
    'demoAccounts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'kind', case when st.id is not null then 'staff' else 'patient' end,
        'id', d.id, 'name', coalesce(p.name, st.name), 'email', coalesce(p.email, st.email),
        'linked', case when st.id is not null then st.user_id is not null else p.id is not null and p.user_id is not null end
      ) order by d.ord)
      from (values (1, 'p1'), (2, 't1'), (3, 't2'), (4, 'a1')) as d(ord, id)
      left join public.patients p on p.id = d.id
      left join public.staff st on st.id = d.id
    ), '[]'::jsonb)
  )
$$;

-- ---------------------------------------------------------------------
-- 7. Booking, approval and visit lifecycle
-- ---------------------------------------------------------------------

-- Patient online request. Reserves a bed as Pending for the configured hold.
create or replace function public.book_appointment(
  p_service_id text, p_date date, p_start integer, p_consent boolean
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_pid text := public.current_patient_id();
  v_pname text;
  v_svc public.services%rowtype;
  sc record;
  v_today date := public.clinic_today();
  v_hold integer;
  v_pending integer;
  v_expires timestamptz;
  v_id text;
  v_tz text;
begin
  if v_pid is null then raise exception 'Only signed-in patients can request an appointment.' using errcode = '42501'; end if;
  if not coalesce(p_consent, false) then raise exception 'Please tick the privacy consent box before submitting a request.'; end if;

  select * into v_svc from public.services where id = p_service_id and active;
  if not found then raise exception 'That service is not available right now. Please pick another.'; end if;

  perform public.expire_holds();

  if p_date is null or p_date < v_today then raise exception 'That date has already passed. Please pick a new date.'; end if;
  if p_date > v_today + 60 then raise exception 'Online booking is open up to 60 days ahead.'; end if;
  if p_start is null then raise exception 'Pick a start time.'; end if;

  perform pg_advisory_xact_lock(hashtextextended('physiocare:slots:' || p_date::text, 0));

  select * into sc from public.sched_for(p_date);
  if sc.closed or p_start < sc.w_open or p_start + v_svc.duration > sc.w_close
     or (p_date = v_today and p_start <= public.clinic_minute()) then
    raise exception 'That time is outside the clinic’s bookable hours. Please choose another.';
  end if;

  if public.free_for(p_date, p_start, v_svc.duration, null, false) <= 0 then
    raise exception 'Sorry — that slot is already full. Please choose another time.';
  end if;

  if public.has_patient_overlap(v_pid, p_date, p_start, v_svc.duration, null, false) then
    raise exception 'You already have another appointment that overlaps this time. Please choose a different slot.';
  end if;

  select count(*) into v_pending from public.appointments
  where patient_id = v_pid and status = 'Pending' and (expires_at is null or expires_at > now());
  if v_pending >= 3 then
    raise exception 'You already have 3 pending requests. Please wait for the clinic to review them before requesting more.';
  end if;

  select hold_minutes, timezone into v_hold, v_tz from public.clinic_settings where id = 1;
  v_expires := now() + make_interval(mins => v_hold);
  v_id := 'a-' || replace(gen_random_uuid()::text, '-', '');
  select name into v_pname from public.patients where id = v_pid;

  insert into public.appointments (id, patient_id, service_id, date, start_min, duration, status, source, confirmed, created_at, expires_at, history)
  values (v_id, v_pid, v_svc.id, p_date, p_start, v_svc.duration, 'Pending', 'Online', false, now(), v_expires,
          jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Requested online')));

  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
  values
    ('staff', v_pid, v_id, 'request', 'In-app', 'New appointment request',
     v_pname || ' requested ' || v_svc.name || ' on ' || public.fmt_date_short(p_date) || ' at ' || public.fmt_time_min(p_start)
     || '. Held for ' || public.fmt_hold(v_hold) || '.'),
    ('patient', v_pid, v_id, 'booking', 'In-app', 'Request received',
     'We received your request for ' || v_svc.name || ' on ' || public.fmt_date_short(p_date) || ' at ' || public.fmt_time_min(p_start)
     || '. Your bed is held until ' || to_char(v_expires at time zone v_tz, 'FMHH12:MI AM') || ' while the clinic reviews it.');

  return jsonb_build_object('id', v_id, 'status', 'Pending', 'expiresAt', public.epoch_ms(v_expires));
end;
$$;

-- Staff walk-in / phone booking. Confirms immediately and can create a new
-- patient record (without a login) when p_patient_id is null or '_new'.
create or replace function public.book_walkin(
  p_patient_id text, p_new_name text, p_new_phone text, p_service_id text,
  p_date date, p_start integer, p_source text, p_consent boolean
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_sname text;
  v_svc public.services%rowtype;
  sc record;
  v_pid text;
  v_pname text;
  v_today date := public.clinic_today();
  v_src text;
  v_new boolean := false;
  v_id text;
  v_th text;
  v_consent boolean;
begin
  if v_sid is null then raise exception 'Only clinic staff can create bookings.' using errcode = '42501'; end if;
  select name into v_sname from public.staff where id = v_sid;

  if p_date is null or p_date < v_today or p_date > v_today + 60 then
    raise exception 'Pick a valid date within the next 60 days.';
  end if;
  select * into v_svc from public.services where id = p_service_id and active;
  if not found then raise exception 'Choose an active service.'; end if;
  if p_start is null then raise exception 'Pick an available start time.'; end if;
  if not coalesce(p_consent, false) then
    raise exception 'Record the patient’s data privacy consent before confirming the booking.';
  end if;

  perform public.expire_holds();
  perform pg_advisory_xact_lock(hashtextextended('physiocare:slots:' || p_date::text, 0));

  if public.free_for(p_date, p_start, v_svc.duration, null, false) <= 0 then
    raise exception 'That time slot is now full or outside clinic hours. Please choose another time.';
  end if;

  if p_patient_id is null or p_patient_id = '_new' then
    if length(trim(coalesce(p_new_name, ''))) < 2 then raise exception 'Enter the new patient’s full name.'; end if;
    select s.id into v_th from public.staff s
     where s.role = 'therapist' and s.active
     order by (select count(*) from public.patients p where p.therapist_id = s.id) asc, s.id limit 1;
    v_pid := 'p-' || replace(gen_random_uuid()::text, '-', '');
    insert into public.patients (id, name, email, phone, therapist_id, condition, joined, consent, consent_at)
    values (v_pid, left(trim(p_new_name), 120), '', left(trim(coalesce(p_new_phone, '')), 60), v_th,
            'New patient — assessment pending', v_today, true, now());
    insert into public.consents (patient_id, context) values (v_pid, 'walk-in-booking');
    v_new := true;
    v_pname := left(trim(p_new_name), 120);
  else
    select id, name, consent into v_pid, v_pname, v_consent from public.patients where id = p_patient_id for update;
    if not found then raise exception 'Choose a patient.'; end if;
    if not v_consent then
      update public.patients set consent = true, consent_at = coalesce(consent_at, now()) where id = v_pid;
      insert into public.consents (patient_id, context) values (v_pid, 'walk-in-booking');
    end if;
  end if;

  if public.has_patient_overlap(v_pid, p_date, p_start, v_svc.duration, null, true) then
    raise exception '% already has an approved appointment overlapping %. Choose another time.', v_pname, public.fmt_time_min(p_start);
  end if;

  v_src := case when lower(coalesce(p_source, '')) = 'phone' then 'Phone' else 'Walk-in' end;
  v_id := 'a-' || replace(gen_random_uuid()::text, '-', '');
  insert into public.appointments (id, patient_id, service_id, date, start_min, duration, status, source, confirmed, created_at, expires_at, history)
  values (v_id, v_pid, v_svc.id, p_date, p_start, v_svc.duration, 'Approved', v_src, true, now(), null,
          jsonb_build_array(
            jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Booked by ' || v_sname || ' (' || v_src || ')'),
            jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Approved at booking')
          ));

  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
  values ('patient', v_pid, v_id, 'approved', public.channels_text(), 'Appointment confirmed',
          'Your ' || v_svc.name || ' appointment on ' || public.fmt_date_long(p_date) || ' at ' || public.fmt_time_min(p_start)
          || ' has been booked and confirmed by the clinic. Please arrive 10 minutes early.');

  return jsonb_build_object('id', v_id, 'patientId', v_pid, 'createdPatient', v_new);
end;
$$;

create or replace function public.approve_appointment(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_sname text;
  a public.appointments%rowtype;
  v_svc public.services%rowtype;
  v_pname text;
begin
  if v_sid is null then raise exception 'Only clinic staff can approve requests.' using errcode = '42501'; end if;
  perform public.expire_holds();
  select * into a from public.appointments where id = p_id for update;
  if not found then raise exception 'Appointment not found.'; end if;
  if a.status <> 'Pending' or (a.expires_at is not null and a.expires_at <= now()) then
    raise exception 'That request is no longer pending — the hold has expired or it was already handled.';
  end if;
  select * into v_svc from public.services where id = a.service_id;
  select name into v_pname from public.patients where id = a.patient_id;

  perform pg_advisory_xact_lock(hashtextextended('physiocare:slots:' || a.date::text, 0));

  if public.free_for(a.date, a.start_min, a.duration, a.id, true) <= 0 then
    raise exception 'Cannot approve — this slot no longer has a free bed for %. Reschedule or reject the request.', v_pname;
  end if;
  if public.has_patient_overlap(a.patient_id, a.date, a.start_min, a.duration, a.id, true) then
    raise exception '% already has an approved appointment overlapping this time. Reschedule or reject this request.', v_pname;
  end if;

  select name into v_sname from public.staff where id = v_sid;
  update public.appointments
     set status = 'Approved', expires_at = null, confirmed = false,
         history = history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Approved by ' || v_sname))
   where id = a.id;

  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
  values ('patient', a.patient_id, a.id, 'approved', public.channels_text(), 'Appointment approved',
          'Your ' || v_svc.name || ' appointment on ' || public.fmt_date_long(a.date) || ' at ' || public.fmt_time_min(a.start_min)
          || ' is approved and your treatment bed is reserved. Please arrive 10 minutes early.');

  return jsonb_build_object('id', a.id, 'status', 'Approved');
end;
$$;

create or replace function public.reject_appointment(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_sname text;
  a public.appointments%rowtype;
  v_svc public.services%rowtype;
  v_phone text;
begin
  if v_sid is null then raise exception 'Only clinic staff can reject requests.' using errcode = '42501'; end if;
  perform public.expire_holds();
  select * into a from public.appointments where id = p_id for update;
  if not found then raise exception 'Appointment not found.'; end if;
  if a.status <> 'Pending' then raise exception 'Only pending requests can be rejected.'; end if;
  select * into v_svc from public.services where id = a.service_id;
  select name into v_sname from public.staff where id = v_sid;
  select phone into v_phone from public.clinic_settings where id = 1;

  update public.appointments
     set status = 'Rejected', expires_at = null,
         history = history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Rejected by ' || v_sname))
   where id = a.id;

  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
  values ('patient', a.patient_id, a.id, 'rejected', public.channels_text(), 'Request could not be approved',
          'We’re sorry — your request for ' || v_svc.name || ' on ' || public.fmt_date_short(a.date) || ' at ' || public.fmt_time_min(a.start_min)
          || ' could not be accommodated. The held slot was released. Please book another available time or call ' || coalesce(v_phone, 'the clinic') || '.');

  return jsonb_build_object('id', a.id, 'status', 'Rejected');
end;
$$;

create or replace function public.cancel_appointment(p_id text, p_as text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_as text := lower(coalesce(p_as, 'staff'));
  v_sid text;
  v_pid text;
  v_sname text;
  a public.appointments%rowtype;
  v_svc public.services%rowtype;
  v_pname text;
  v_phone text;
begin
  if v_as not in ('patient', 'staff') then raise exception 'Invalid cancellation type.'; end if;
  perform public.expire_holds();
  select * into a from public.appointments where id = p_id for update;
  if not found then raise exception 'Appointment not found.'; end if;

  if v_as = 'patient' then
    v_pid := public.current_patient_id();
    if v_pid is null or a.patient_id <> v_pid then
      raise exception 'You can only manage your own appointments.' using errcode = '42501';
    end if;
  else
    v_sid := public.current_staff_id();
    if v_sid is null then raise exception 'Only clinic staff can manage appointments.' using errcode = '42501'; end if;
    select name into v_sname from public.staff where id = v_sid;
  end if;

  if a.status not in ('Pending', 'Approved') then
    raise exception 'Only upcoming pending or approved appointments can be cancelled.';
  end if;

  select * into v_svc from public.services where id = a.service_id;
  select p.name, c.phone into v_pname, v_phone from public.patients p join public.clinic_settings c on c.id = 1 where p.id = a.patient_id;

  update public.appointments
     set status = 'Cancelled', expires_at = null,
         history = history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()),
           'text', case when v_as = 'patient' then 'Cancelled by patient' else 'Cancelled by ' || v_sname end))
   where id = a.id;

  if v_as = 'patient' then
    insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
    values ('staff', a.patient_id, a.id, 'cancelled', 'In-app', 'Appointment cancelled by patient',
            v_pname || ' cancelled ' || v_svc.name || ' on ' || public.fmt_date_short(a.date) || ' at ' || public.fmt_time_min(a.start_min) || '. The bed is now open.');
  else
    insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
    values ('patient', a.patient_id, a.id, 'cancelled', public.channels_text(), 'Appointment cancelled by clinic',
            'Your ' || v_svc.name || ' appointment on ' || public.fmt_date_short(a.date) || ' at ' || public.fmt_time_min(a.start_min)
            || ' was cancelled by the clinic. Please book another time or call us at ' || coalesce(v_phone, 'the clinic') || '.');
  end if;

  return jsonb_build_object('id', a.id, 'status', 'Cancelled');
end;
$$;

create or replace function public.reschedule_appointment(
  p_id text, p_date date, p_start integer, p_as text
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_as text := lower(coalesce(p_as, 'staff'));
  v_sid text;
  v_pid text;
  v_sname text;
  a public.appointments%rowtype;
  v_svc public.services%rowtype;
  v_pname text;
  v_today date := public.clinic_today();
  v_hold integer;
  v_expires timestamptz;
  v_was_pending boolean;
  v_new_status text;
  v_old_txt text;
  v_new_txt text;
begin
  if v_as not in ('patient', 'staff') then raise exception 'Invalid reschedule type.'; end if;
  perform public.expire_holds();
  select * into a from public.appointments where id = p_id for update;
  if not found then raise exception 'Appointment not found.'; end if;

  if v_as = 'patient' then
    v_pid := public.current_patient_id();
    if v_pid is null or a.patient_id <> v_pid then
      raise exception 'You can only reschedule your own appointments.' using errcode = '42501';
    end if;
  else
    v_sid := public.current_staff_id();
    if v_sid is null then raise exception 'Only clinic staff can reschedule appointments.' using errcode = '42501'; end if;
    select name into v_sname from public.staff where id = v_sid;
  end if;

  if a.status not in ('Pending', 'Approved') then
    raise exception 'Only pending or approved appointments can be rescheduled.';
  end if;
  if (a.expires_at is not null and a.expires_at <= now()) then
    raise exception 'That request is no longer pending — the hold has expired.';
  end if;

  if p_date is null or p_date < v_today then raise exception 'Pick a date that is not in the past.'; end if;
  if p_date > v_today + 60 then raise exception 'Reschedule is open up to 60 days ahead.'; end if;
  if p_start is null then raise exception 'Pick a new start time.'; end if;
  if p_date = a.date and p_start = a.start_min then
    raise exception 'That is already the appointment’s current time. Pick a different slot.';
  end if;

  select * into v_svc from public.services where id = a.service_id;
  select name into v_pname from public.patients where id = a.patient_id;
  select hold_minutes into v_hold from public.clinic_settings where id = 1;

  perform pg_advisory_xact_lock(hashtextextended('physiocare:slots:' || p_date::text, 0));

  if public.free_for(p_date, p_start, a.duration, a.id, false) <= 0 then
    raise exception 'That slot is no longer available. Please pick another time.';
  end if;
  if public.has_patient_overlap(a.patient_id, p_date, p_start, a.duration, a.id, false) then
    raise exception '% already has another appointment at that time. Pick a different slot.', v_pname;
  end if;

  v_old_txt := public.fmt_date_short(a.date) || ' at ' || public.fmt_time_min(a.start_min);
  v_new_txt := public.fmt_date_short(p_date) || ' at ' || public.fmt_time_min(p_start);
  v_was_pending := (v_as = 'staff' and a.status = 'Pending');

  if v_as = 'patient' then
    v_new_status := 'Pending';
    v_expires := now() + make_interval(mins => v_hold);
  elsif v_was_pending then
    v_new_status := 'Pending';
    v_expires := now() + make_interval(mins => v_hold);
  else
    v_new_status := a.status;
    v_expires := null;
  end if;

  update public.appointments
     set date = p_date, start_min = p_start, status = v_new_status, expires_at = v_expires, confirmed = false,
         history = history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()),
           'text', 'Rescheduled' || case when v_as = 'patient' then ' by patient' else ' by ' || v_sname end || ': ' || v_old_txt || ' → ' || v_new_txt))
   where id = a.id;

  if v_as = 'patient' then
    insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
    values
      ('patient', a.patient_id, a.id, 'reschedule', 'In-app', 'Reschedule request received',
       'We received your request to move ' || v_svc.name || ' to ' || v_new_txt || '. Your bed is held for ' || public.fmt_hold(v_hold) || ' while the clinic reviews it.'),
      ('staff', a.patient_id, a.id, 'request', 'In-app', 'Appointment rescheduled by patient',
       v_pname || ' moved ' || v_svc.name || ' from ' || v_old_txt || ' to ' || v_new_txt || '. Awaiting approval — held for ' || public.fmt_hold(v_hold) || '.');
  else
    insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
    values ('patient', a.patient_id, a.id, 'reschedule', public.channels_text(),
            case when v_was_pending then 'Appointment request moved' else 'Appointment rescheduled' end,
            case when v_was_pending
              then 'The clinic moved your requested ' || v_svc.name || ' appointment to ' || v_new_txt || '. It is still awaiting approval.'
              else 'Your ' || v_svc.name || ' appointment has been moved to ' || v_new_txt || '. Please arrive 10 minutes early.' end);
  end if;

  return jsonb_build_object('id', a.id, 'status', v_new_status, 'expiresAt', public.epoch_ms(v_expires));
end;
$$;

create or replace function public.confirm_attendance(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_pid text := public.current_patient_id();
  a public.appointments%rowtype;
  v_pname text;
  v_svc public.services%rowtype;
begin
  if v_pid is null then raise exception 'Only signed-in patients can confirm attendance.' using errcode = '42501'; end if;
  perform public.expire_holds();
  select * into a from public.appointments where id = p_id for update;
  if not found or a.patient_id <> v_pid then raise exception 'Appointment not found.'; end if;
  if a.status <> 'Approved' or (a.date + make_interval(mins => a.start_min)) <= public.clinic_now() then
    raise exception 'Only approved upcoming visits can be confirmed.';
  end if;
  select name into v_pname from public.patients where id = v_pid;
  select * into v_svc from public.services where id = a.service_id;

  update public.appointments
     set confirmed = true,
         history = history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Attendance confirmed by patient'))
   where id = a.id;

  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
  values ('staff', a.patient_id, a.id, 'booking', 'In-app', 'Patient confirmed attendance',
          v_pname || ' confirmed attendance for ' || v_svc.name || ' on ' || public.fmt_date_short(a.date) || ' at ' || public.fmt_time_min(a.start_min) || '.');

  return jsonb_build_object('id', a.id, 'confirmed', true);
end;
$$;

create or replace function public.complete_appointment(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_sname text;
  a public.appointments%rowtype;
  v_svc public.services%rowtype;
begin
  if v_sid is null then raise exception 'Only clinic staff can update visits.' using errcode = '42501'; end if;
  select * into a from public.appointments where id = p_id for update;
  if not found then raise exception 'Appointment not found.'; end if;
  if a.status <> 'Approved' then raise exception 'Only approved visits can be marked completed.'; end if;
  select name into v_sname from public.staff where id = v_sid;
  select * into v_svc from public.services where id = a.service_id;

  update public.appointments
     set status = 'Completed',
         history = history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Visit marked completed by ' || v_sname))
   where id = a.id;

  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
  values ('patient', a.patient_id, a.id, 'completed', 'In-app', 'Visit completed',
          'Your ' || v_svc.name || ' session on ' || public.fmt_date_short(a.date) || ' is recorded as completed. Keep up with your home exercise plan!');
  return jsonb_build_object('id', a.id, 'status', 'Completed');
end;
$$;

create or replace function public.miss_appointment(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_sname text;
  a public.appointments%rowtype;
  v_svc public.services%rowtype;
  v_phone text;
begin
  if v_sid is null then raise exception 'Only clinic staff can update visits.' using errcode = '42501'; end if;
  select * into a from public.appointments where id = p_id for update;
  if not found then raise exception 'Appointment not found.'; end if;
  if a.status <> 'Approved' then raise exception 'Only approved visits can be marked missed.'; end if;
  select name into v_sname from public.staff where id = v_sid;
  select * into v_svc from public.services where id = a.service_id;
  select phone into v_phone from public.clinic_settings where id = 1;

  update public.appointments
     set status = 'Missed',
         history = history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(now()), 'text', 'Marked as missed by ' || v_sname))
   where id = a.id;

  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
  values ('patient', a.patient_id, a.id, 'missed', public.channels_text(), 'We missed you at your appointment',
          'Your ' || v_svc.name || ' appointment on ' || public.fmt_date_short(a.date) || ' at ' || public.fmt_time_min(a.start_min)
          || ' was marked as missed. If you still need this session, please book a new time or call ' || coalesce(v_phone, 'the clinic') || '.');
  return jsonb_build_object('id', a.id, 'status', 'Missed');
end;
$$;

create or replace function public.send_manual_reminder(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  a public.appointments%rowtype;
  v_svc public.services%rowtype;
begin
  if v_sid is null then raise exception 'Only clinic staff can send reminders.' using errcode = '42501'; end if;
  select * into a from public.appointments where id = p_id;
  if not found then raise exception 'Appointment not found.'; end if;
  if a.status <> 'Approved' then raise exception 'Only approved visits can receive a reminder.'; end if;
  if (a.date + make_interval(mins => a.start_min)) <= public.clinic_now() then
    raise exception 'This visit has already started or passed — reminders are only for upcoming visits.';
  end if;
  select * into v_svc from public.services where id = a.service_id;

  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body)
  values ('patient', a.patient_id, a.id, 'manual', public.channels_text(), 'Appointment reminder',
          'Reminder: You have a physical therapy appointment (' || v_svc.name || ') on ' || public.fmt_date_long(a.date) || ' at '
          || public.fmt_time_min(a.start_min) || '. Please arrive 10 minutes early.');
  return jsonb_build_object('sent', true);
end;
$$;

create or replace function public.mark_notifications_read()
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_n integer := 0;
  v_pid text := public.current_patient_id();
  v_staff boolean := public.is_staff();
begin
  if auth.uid() is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  update public.notifications
     set read = true
   where read = false
     and ((audience = 'staff' and v_staff) or (audience = 'patient' and v_pid is not null and patient_id = v_pid));
  get diagnostics v_n = row_count;
  return jsonb_build_object('updated', v_n);
end;
$$;

-- ---------------------------------------------------------------------
-- 8. Patient profile, clinical notes and therapist assignment
-- ---------------------------------------------------------------------

create or replace function public.save_my_profile(
  p_name text, p_phone text, p_dob date, p_sex text, p_address text, p_emergency text
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_pid text := public.current_patient_id();
  v_name text := trim(coalesce(p_name, ''));
begin
  if v_pid is null then raise exception 'Only signed-in patients can update this profile.' using errcode = '42501'; end if;
  if length(v_name) < 2 then raise exception 'Please enter your full name.'; end if;
  update public.patients
     set name = left(v_name, 120), phone = left(trim(coalesce(p_phone, '')), 60), dob = p_dob,
         sex = left(trim(coalesce(p_sex, '')), 40), address = left(trim(coalesce(p_address, '')), 200),
         emergency = left(trim(coalesce(p_emergency, '')), 160)
   where id = v_pid;
  return jsonb_build_object('saved', true);
end;
$$;

create or replace function public.save_clinical_notes(p_patient_id text, p_condition text, p_notes text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
begin
  if v_sid is null or not public.is_therapist() then
    raise exception 'Only the patient’s assigned therapist can edit clinical notes.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.patients where id = p_patient_id and therapist_id = v_sid) then
    raise exception 'Only the patient’s assigned therapist can edit clinical notes.' using errcode = '42501';
  end if;
  update public.patients
     set condition = coalesce(nullif(left(trim(coalesce(p_condition, '')), 160), ''), condition),
         notes = left(trim(coalesce(p_notes, '')), 800)
   where id = p_patient_id;
  return jsonb_build_object('saved', true);
end;
$$;

create or replace function public.reassign_patient(p_patient_id text, p_therapist_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_pname text;
  v_old text;
  v_old_name text;
  v_new_name text;
begin
  if v_sid is null or not public.is_admin() then
    raise exception 'Only the clinic administrator can reassign patients.' using errcode = '42501';
  end if;
  select name, therapist_id into v_pname, v_old from public.patients where id = p_patient_id for update;
  if not found then raise exception 'Patient not found.'; end if;
  select name into v_new_name from public.staff where id = p_therapist_id and role = 'therapist' and active;
  if v_new_name is null then raise exception 'Choose an active therapist.'; end if;
  select name into v_old_name from public.staff where id = v_old;

  update public.patients set therapist_id = p_therapist_id where id = p_patient_id;

  insert into public.notifications (audience, patient_id, type, channel, title, body)
  values ('staff', p_patient_id, 'booking', 'In-app', 'Patient reassigned',
          v_pname || ' is now assigned to ' || v_new_name
          || case when v_old_name is not null then ' (previously ' || v_old_name || ')' else '' end
          || '. Home-exercise prescribing rights moved with the assignment.');
  return jsonb_build_object('patientId', p_patient_id, 'therapistId', p_therapist_id);
end;
$$;

-- ---------------------------------------------------------------------
-- 9. Clinic settings, scheduling rules and date overrides
-- ---------------------------------------------------------------------

create or replace function public.save_clinic_settings(p_name text, p_address text, p_phone text, p_email text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text := trim(coalesce(p_name, ''));
  v_email text := trim(coalesce(p_email, ''));
begin
  if not public.is_admin() then raise exception 'Only the clinic administrator can change clinic settings.' using errcode = '42501'; end if;
  if length(v_name) < 2 then raise exception 'Enter a clinic name.'; end if;
  if v_email <> '' and v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid clinic email address.'; end if;
  update public.clinic_settings
     set clinic_name = left(v_name, 120), address = left(trim(coalesce(p_address, '')), 240),
         phone = left(trim(coalesce(p_phone, '')), 60), email = left(v_email, 120)
   where id = 1;
  return jsonb_build_object('saved', true);
end;
$$;

create or replace function public.save_scheduling_rules(p_open time, p_close time, p_beds integer, p_hold integer)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  d date;
  v_err text;
  v_beds integer := coalesce(p_beds, 0);
begin
  if v_sid is null or not public.is_admin() then
    raise exception 'Only the clinic administrator can change scheduling rules.' using errcode = '42501';
  end if;
  if p_open is null or p_close is null
     or (extract(hour from p_close)::integer * 60 + extract(minute from p_close)::integer)
        - (extract(hour from p_open)::integer * 60 + extract(minute from p_open)::integer) < 30 then
    raise exception 'Closing time must be at least 30 minutes after opening time.';
  end if;
  if v_beds < 1 or v_beds > 6 then raise exception 'Treatment beds must be a whole number between 1 and 6.'; end if;
  if p_hold is null or p_hold < 15 or p_hold > 480 then raise exception 'Hold window must be between 15 and 480 minutes.'; end if;

  perform public.expire_holds();
  for d in
    select distinct a.date from public.appointments a
    where a.date >= public.clinic_today()
      and (a.status = 'Approved' or (a.status = 'Pending' and (a.expires_at is null or a.expires_at > now())))
    order by a.date
  loop
    v_err := public.conflict_for_day(d, false, '', p_open, p_close, v_beds, v_beds);
    if v_err is not null then raise exception '%: %', public.fmt_date_short(d), v_err; end if;
  end loop;

  update public.clinic_settings set open_time = p_open, close_time = p_close, beds = v_beds, hold_minutes = p_hold where id = 1;
  return jsonb_build_object('saved', true);
end;
$$;

create or replace function public.save_reminder_settings(
  p_day_before boolean, p_day_before_time text, p_same_day boolean, p_same_day_time text,
  p_email boolean, p_sms boolean
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_db text := coalesce(p_day_before_time, '');
  v_sd text := coalesce(p_same_day_time, '');
  v_rem jsonb;
begin
  if not public.is_admin() then raise exception 'Only the clinic administrator can change reminder settings.' using errcode = '42501'; end if;
  if v_db !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or v_sd !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
    raise exception 'Enter valid reminder times.';
  end if;
  v_rem := jsonb_build_object('dayBefore', coalesce(p_day_before, false), 'dayBeforeTime', v_db,
                              'sameDay', coalesce(p_same_day, false), 'sameDayTime', v_sd,
                              'email', coalesce(p_email, false), 'sms', coalesce(p_sms, false));
  update public.clinic_settings set reminders = v_rem where id = 1;
  perform public.run_clinic_automations();
  return jsonb_build_object('saved', true);
end;
$$;

create or replace function public.save_schedule_override(
  p_date date, p_closed boolean, p_half_day text, p_open time, p_close time,
  p_on_duty integer, p_reason text
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  s public.clinic_settings%rowtype;
  v_closed boolean := coalesce(p_closed, false);
  v_half text;
  v_open_t time;
  v_close_t time;
  v_on_duty integer;
  v_reason text;
  v_err text;
  v_open integer;
  v_close integer;
begin
  if v_sid is null then raise exception 'Only clinic staff can change schedules.' using errcode = '42501'; end if;
  if p_date is null or p_date < public.clinic_today() then
    raise exception 'Only today or future dates can be changed.';
  end if;
  select * into s from public.clinic_settings where id = 1;

  v_half := case when v_closed then '' when p_half_day in ('AM', 'PM') then p_half_day else '' end;
  v_open_t := coalesce(p_open, s.open_time);
  v_close_t := coalesce(p_close, s.close_time);
  v_on_duty := greatest(0, least(s.beds, coalesce(p_on_duty, s.beds)));
  v_reason := left(trim(coalesce(p_reason, '')), 120);

  if not v_closed then
    v_open := extract(hour from v_open_t)::integer * 60 + extract(minute from v_open_t)::integer;
    v_close := extract(hour from v_close_t)::integer * 60 + extract(minute from v_close_t)::integer;
    if p_open is null or p_close is null then raise exception 'Enter both an opening and a closing time.'; end if;
    if v_close <= v_open then raise exception 'Closing time must be after the opening time.'; end if;
    if v_close - v_open < 30 then raise exception 'Opening hours must allow at least one 30-minute slot.'; end if;
    if v_half = 'AM' and (v_open >= 720 or least(v_close, 720) - v_open < 30) then
      raise exception 'Morning-only needs an opening time before 12:00 PM that leaves at least one 30-minute slot.';
    end if;
    if v_half = 'PM' and v_close - greatest(v_open, 780) < 30 then
      raise exception 'Afternoon-only needs a closing time after 1:00 PM that leaves at least one 30-minute slot.';
    end if;
  end if;

  perform public.expire_holds();
  v_err := public.conflict_for_day(p_date, v_closed, v_half, v_open_t, v_close_t, s.beds, v_on_duty);
  if v_err is not null then raise exception '%', v_err; end if;

  insert into public.schedule_overrides (date, closed, half_day, open_time, close_time, therapists_on_duty, reason, updated_by)
  values (p_date, v_closed, v_half, v_open_t, v_close_t, v_on_duty, v_reason, v_sid)
  on conflict (date) do update
    set closed = excluded.closed, half_day = excluded.half_day, open_time = excluded.open_time, close_time = excluded.close_time,
        therapists_on_duty = excluded.therapists_on_duty, reason = excluded.reason, updated_by = excluded.updated_by, updated_at = now();

  return jsonb_build_object('date', to_char(p_date, 'YYYY-MM-DD'), 'closed', v_closed, 'halfDay', v_half, 'therapistsOnDuty', v_on_duty);
end;
$$;

create or replace function public.reset_schedule_override(p_date date)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  s public.clinic_settings%rowtype;
  v_err text;
begin
  if v_sid is null then raise exception 'Only clinic staff can change schedules.' using errcode = '42501'; end if;
  if p_date is null then raise exception 'Pick a date.'; end if;
  select * into s from public.clinic_settings where id = 1;
  perform public.expire_holds();
  v_err := public.conflict_for_day(p_date, false, '', s.open_time, s.close_time, s.beds, s.beds);
  if v_err is not null then raise exception '%', v_err; end if;
  delete from public.schedule_overrides where date = p_date;
  return jsonb_build_object('date', to_char(p_date, 'YYYY-MM-DD'), 'reset', true);
end;
$$;

-- ---------------------------------------------------------------------
-- 10. Services (admin only)
-- ---------------------------------------------------------------------

create or replace function public.save_service(
  p_id text, p_name text, p_category text, p_duration integer, p_icon text, p_color text,
  p_description text, p_prep text, p_active boolean default true
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_id text := nullif(trim(coalesce(p_id, '')), '');
  v_name text := trim(coalesce(p_name, ''));
  v_cat text := trim(coalesce(p_category, ''));
  v_desc text := trim(coalesce(p_description, ''));
  v_prep text := trim(coalesce(p_prep, ''));
  v_icon text := coalesce(nullif(trim(p_icon), ''), 'activity');
  v_color text := coalesce(nullif(trim(p_color), ''), 'blue');
  v_active boolean := coalesce(p_active, true);
  v_old public.services%rowtype;
  v_upcoming integer;
begin
  if v_sid is null or not public.is_admin() then
    raise exception 'Only the clinic administrator can manage services.' using errcode = '42501';
  end if;
  if length(v_name) < 3 then raise exception 'Enter a service name.'; end if;
  if v_cat = '' then raise exception 'Enter a category.'; end if;
  if p_duration is null or p_duration not in (30, 60, 90, 120) then raise exception 'Choose a valid session length.'; end if;
  if v_desc = '' then raise exception 'Add a short description.'; end if;
  if v_icon not in ('activity', 'zap', 'heart', 'shield', 'compass', 'sparkles') then raise exception 'Choose an icon and accent colour.'; end if;
  if v_color not in ('blue', 'green', 'amber', 'purple', 'teal') then raise exception 'Choose an icon and accent colour.'; end if;
  if exists (select 1 from public.services where lower(name) = lower(v_name) and id <> coalesce(v_id, '')) then
    raise exception 'A service with that name already exists.';
  end if;

  if v_id is null then
    v_id := 'svc-' || replace(gen_random_uuid()::text, '-', '');
    insert into public.services (id, name, category, duration, icon, color, description, prep, active, sort_order)
    values (v_id, left(v_name, 80), left(v_cat, 60), p_duration, v_icon, v_color, left(v_desc, 600), left(v_prep, 400), true,
            coalesce((select max(sort_order) from public.services), 0) + 1);
  else
    select * into v_old from public.services where id = v_id for update;
    if not found then raise exception 'Service not found.'; end if;
    if v_old.active and not v_active then
      perform public.expire_holds();
      select count(*) into v_upcoming from public.appointments a
      where a.service_id = v_id
        and (a.status = 'Approved' or (a.status = 'Pending' and (a.expires_at is null or a.expires_at > now())));
      if v_upcoming > 0 then
        raise exception 'This service still has pending or approved appointments. Resolve them before deactivating it.';
      end if;
    end if;
    update public.services
       set name = left(v_name, 80), category = left(v_cat, 60), duration = p_duration, icon = v_icon, color = v_color,
           description = left(v_desc, 600), prep = left(v_prep, 400), active = v_active
     where id = v_id;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;

create or replace function public.set_service_active(p_id text, p_active boolean)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_upcoming integer;
  v_name text;
begin
  if not public.is_admin() then raise exception 'Only the clinic administrator can manage services.' using errcode = '42501'; end if;
  select name into v_name from public.services where id = p_id for update;
  if not found then raise exception 'Service not found.'; end if;
  if not coalesce(p_active, false) then
    perform public.expire_holds();
    select count(*) into v_upcoming from public.appointments a
    where a.service_id = p_id
      and (a.status = 'Approved' or (a.status = 'Pending' and (a.expires_at is null or a.expires_at > now())));
    if v_upcoming > 0 then
      raise exception 'Cannot deactivate “%” — % upcoming appointment% still use it. Reschedule or cancel them first.',
        v_name, v_upcoming, case when v_upcoming = 1 then '' else 's' end;
    end if;
  end if;
  update public.services set active = coalesce(p_active, false) where id = p_id;
  return jsonb_build_object('id', p_id, 'active', coalesce(p_active, false));
end;
$$;

-- ---------------------------------------------------------------------
-- 11. Exercise video library (therapists only)
-- ---------------------------------------------------------------------

create or replace function public.save_video(
  p_id text, p_title text, p_category text, p_demo text, p_description text,
  p_instructions text, p_reps text, p_frequency text, p_url text
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_id text := nullif(trim(coalesce(p_id, '')), '');
  v_title text := trim(coalesce(p_title, ''));
  v_cat text := coalesce(nullif(trim(p_category), ''), 'Lower limb');
  v_demo text := coalesce(nullif(trim(p_demo), ''), 'knee');
  v_desc text := trim(coalesce(p_description, ''));
  v_instr text := trim(coalesce(p_instructions, ''));
  v_reps text := trim(coalesce(p_reps, ''));
  v_freq text := trim(coalesce(p_frequency, ''));
  v_url text := trim(coalesce(p_url, ''));
begin
  if v_sid is null or not public.is_therapist() then
    raise exception 'Only therapists can manage the exercise video library.' using errcode = '42501';
  end if;
  if length(v_title) < 3 then raise exception 'Enter an exercise title.'; end if;
  if v_demo not in ('knee', 'shoulder', 'ankle', 'march', 'grip') then raise exception 'Choose a built-in demonstration.'; end if;
  if v_url <> '' and v_url !~* '^https?://' then raise exception 'The video link must start with http:// or https://.'; end if;
  if v_instr = '' then raise exception 'Add default instructions for this exercise.'; end if;
  if v_reps = '' or v_freq = '' then raise exception 'Add default repetitions and frequency.'; end if;
  if exists (select 1 from public.videos where lower(title) = lower(v_title) and id <> coalesce(v_id, '')) then
    if v_id is null then raise exception 'A video with that title already exists. Edit it instead.';
    else raise exception 'Another video already uses that title.'; end if;
  end if;

  if v_id is null then
    v_id := 'v-' || replace(gen_random_uuid()::text, '-', '');
    insert into public.videos (id, title, category, demo, duration, url, description, instructions, reps, frequency, created_by)
    values (v_id, left(v_title, 100), left(v_cat, 60), v_demo, '0:08', left(v_url, 600), left(v_desc, 400),
            left(v_instr, 1200), left(v_reps, 80), left(v_freq, 80), v_sid);
  else
    if not exists (select 1 from public.videos where id = v_id) then raise exception 'Video not found.'; end if;
    update public.videos
       set title = left(v_title, 100), category = left(v_cat, 60), demo = v_demo, url = left(v_url, 600),
           description = left(v_desc, 400), instructions = left(v_instr, 1200), reps = left(v_reps, 80), frequency = left(v_freq, 80)
     where id = v_id;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;

create or replace function public.delete_video(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_title text;
  v_users integer;
begin
  if v_sid is null or not public.is_therapist() then
    raise exception 'Only therapists can manage the exercise video library.' using errcode = '42501';
  end if;
  select title into v_title from public.videos where id = p_id for update;
  if not found then raise exception 'Video not found.'; end if;
  select count(*) into v_users from public.patient_exercises where video_id = p_id and status = 'active';
  if v_users > 0 then
    raise exception '“%” is used by % active exercise plan%. Archive those plans before deleting the video.',
      v_title, v_users, case when v_users = 1 then '' else 's' end;
  end if;
  delete from public.videos where id = p_id;
  return jsonb_build_object('id', p_id, 'deleted', true);
end;
$$;

-- ---------------------------------------------------------------------
-- 12. Prescribed home exercises (assigned therapist only) and patient logs
-- ---------------------------------------------------------------------

create or replace function public.assign_exercise(
  p_patient_id text, p_video_id text, p_instructions text, p_reps text, p_frequency text, p_notes text
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_sname text;
  v_pname text;
  v_tid text;
  v public.videos%rowtype;
  v_instr text := trim(coalesce(p_instructions, ''));
  v_reps text := trim(coalesce(p_reps, ''));
  v_freq text := trim(coalesce(p_frequency, ''));
  v_notes text := trim(coalesce(p_notes, ''));
  v_id text;
begin
  if v_sid is null or not public.is_therapist() then
    raise exception 'Only therapists can prescribe exercises.' using errcode = '42501';
  end if;
  select name, therapist_id into v_pname, v_tid from public.patients where id = p_patient_id;
  if not found or v_tid is distinct from v_sid then
    raise exception 'Only this patient’s assigned therapist can assign or change exercises.' using errcode = '42501';
  end if;
  select * into v from public.videos where id = p_video_id;
  if not found then raise exception 'Choose an exercise video from the library.'; end if;
  if v_instr = '' then raise exception 'Add instructions for the patient.'; end if;
  if v_reps = '' or v_freq = '' then raise exception 'Set the recommended repetitions and frequency.'; end if;

  select name into v_sname from public.staff where id = v_sid;
  v_id := 'pe-' || replace(gen_random_uuid()::text, '-', '');
  insert into public.patient_exercises (id, patient_id, video_id, name, instructions, reps, frequency, notes, assigned_by, assigned_at, status)
  values (v_id, p_patient_id, v.id, v.title, left(v_instr, 1500), left(v_reps, 100), left(v_freq, 100), left(v_notes, 600), v_sid, now(), 'active');

  insert into public.notifications (audience, patient_id, type, channel, title, body)
  values ('patient', p_patient_id, 'exercise', 'In-app', 'New home exercise assigned',
          v_sname || ' assigned “' || v.title || '” to your home program: ' || left(v_reps, 100) || ', ' || left(v_freq, 100)
          || '. Open My exercise tutorials to watch the video.');
  return jsonb_build_object('id', v_id);
end;
$$;

create or replace function public.update_exercise(
  p_id text, p_video_id text, p_instructions text, p_reps text, p_frequency text, p_notes text
) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_sname text;
  pe public.patient_exercises%rowtype;
  v_tid text;
  v public.videos%rowtype;
  v_instr text := trim(coalesce(p_instructions, ''));
  v_reps text := trim(coalesce(p_reps, ''));
  v_freq text := trim(coalesce(p_frequency, ''));
  v_notes text := trim(coalesce(p_notes, ''));
begin
  if v_sid is null or not public.is_therapist() then
    raise exception 'Only therapists can prescribe exercises.' using errcode = '42501';
  end if;
  select * into pe from public.patient_exercises where id = p_id for update;
  if not found then raise exception 'That exercise plan could not be found.'; end if;
  select therapist_id into v_tid from public.patients where id = pe.patient_id;
  if v_tid is distinct from v_sid then
    raise exception 'Only this patient’s assigned therapist can assign or change exercises.' using errcode = '42501';
  end if;
  select * into v from public.videos where id = p_video_id;
  if not found then raise exception 'Choose an exercise video from the library.'; end if;
  if v_instr = '' then raise exception 'Add instructions for the patient.'; end if;
  if v_reps = '' or v_freq = '' then raise exception 'Set the recommended repetitions and frequency.'; end if;

  select name into v_sname from public.staff where id = v_sid;
  update public.patient_exercises
     set video_id = v.id, name = v.title, instructions = left(v_instr, 1500), reps = left(v_reps, 100),
         frequency = left(v_freq, 100), notes = left(v_notes, 600)
   where id = pe.id;

  insert into public.notifications (audience, patient_id, type, channel, title, body)
  values ('patient', pe.patient_id, 'exercise', 'In-app', 'Home exercise updated',
          v_sname || ' updated “' || v.title || '”: ' || left(v_reps, 100) || ', ' || left(v_freq, 100)
          || '. Check My exercise tutorials for the latest instructions.');
  return jsonb_build_object('id', pe.id);
end;
$$;

create or replace function public.archive_exercise(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  v_sname text;
  pe public.patient_exercises%rowtype;
  v_tid text;
begin
  if v_sid is null or not public.is_therapist() then
    raise exception 'Only therapists can change exercise plans.' using errcode = '42501';
  end if;
  select * into pe from public.patient_exercises where id = p_id for update;
  if not found then raise exception 'That exercise plan could not be found.'; end if;
  select therapist_id into v_tid from public.patients where id = pe.patient_id;
  if v_tid is distinct from v_sid then
    raise exception 'Only this patient’s assigned therapist can change the plan.' using errcode = '42501';
  end if;
  if pe.status = 'archived' then return jsonb_build_object('id', pe.id, 'status', 'archived'); end if;

  select name into v_sname from public.staff where id = v_sid;
  update public.patient_exercises set status = 'archived', archived_at = now() where id = pe.id;
  insert into public.notifications (audience, patient_id, type, channel, title, body)
  values ('patient', pe.patient_id, 'exercise', 'In-app', 'Home exercise plan updated',
          v_sname || ' moved “' || pe.name || '” to your previously assigned tutorials. It is no longer part of your active daily plan.');
  return jsonb_build_object('id', pe.id, 'status', 'archived');
end;
$$;

create or replace function public.remove_exercise(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_sid text := public.current_staff_id();
  pe public.patient_exercises%rowtype;
  v_tid text;
begin
  if v_sid is null or not public.is_therapist() then
    raise exception 'Only therapists can change exercise plans.' using errcode = '42501';
  end if;
  select * into pe from public.patient_exercises where id = p_id for update;
  if not found then raise exception 'That exercise plan could not be found.'; end if;
  select therapist_id into v_tid from public.patients where id = pe.patient_id;
  if v_tid is distinct from v_sid then
    raise exception 'Only this patient’s assigned therapist can change the plan.' using errcode = '42501';
  end if;
  if pe.status <> 'archived' then raise exception 'Only archived tutorials can be removed.'; end if;
  delete from public.patient_exercises where id = pe.id;
  return jsonb_build_object('id', pe.id, 'deleted', true);
end;
$$;

create or replace function public.complete_exercise(p_id text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_pid text := public.current_patient_id();
  pe public.patient_exercises%rowtype;
  v_today date := public.clinic_today();
  v_done boolean;
begin
  if v_pid is null then raise exception 'Only signed-in patients can check in.' using errcode = '42501'; end if;
  select * into pe from public.patient_exercises where id = p_id and patient_id = v_pid and status = 'active' for update;
  if not found then raise exception 'Exercise plan not found.'; end if;
  insert into public.exercise_completions (patient_exercise_id, completed_on)
  values (pe.id, v_today)
  on conflict (patient_exercise_id, completed_on) do nothing;
  return jsonb_build_object('id', pe.id, 'completedOn', to_char(v_today, 'YYYY-MM-DD'), 'alreadyDone', not found);
end;
$$;

create or replace function public.send_exercise_report(p_id text, p_text text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_pid text := public.current_patient_id();
  pe public.patient_exercises%rowtype;
  v_pname text;
  v_text text := trim(coalesce(p_text, ''));
  v_excerpt text;
begin
  if v_pid is null then raise exception 'Only signed-in patients can send reports.' using errcode = '42501'; end if;
  select * into pe from public.patient_exercises where id = p_id and patient_id = v_pid and status = 'active' for update;
  if not found then raise exception 'Exercise plan not found.'; end if;
  if length(v_text) < 3 then raise exception 'Type a short note about how the exercise felt first.'; end if;
  v_text := left(v_text, 600);
  select name into v_pname from public.patients where id = v_pid;
  v_excerpt := left(v_text, 180) || case when length(v_text) > 180 then '…' else '' end;

  insert into public.exercise_reports (patient_exercise_id, patient_id, text) values (pe.id, v_pid, v_text);
  insert into public.notifications (audience, patient_id, type, channel, title, body)
  values ('staff', v_pid, 'report', 'In-app', 'New home-program report', v_pname || ' · ' || pe.name || ': “' || v_excerpt || '”');
  return jsonb_build_object('sent', true);
end;
$$;

-- ---------------------------------------------------------------------
-- 13. Row-level security & grants
-- ---------------------------------------------------------------------
-- The browser gets SELECT only, scoped to what the signed-in user may read.
-- Writes happen exclusively through the SECURITY DEFINER functions above.

alter table public.clinic_settings enable row level security;
alter table public.staff enable row level security;
alter table public.patients enable row level security;
alter table public.profiles enable row level security;
alter table public.services enable row level security;
alter table public.videos enable row level security;
alter table public.schedule_overrides enable row level security;
alter table public.appointments enable row level security;
alter table public.patient_exercises enable row level security;
alter table public.exercise_completions enable row level security;
alter table public.exercise_reports enable row level security;
alter table public.notifications enable row level security;
alter table public.consents enable row level security;

drop policy if exists clinic_settings_read on public.clinic_settings;
drop policy if exists staff_read on public.staff;
drop policy if exists services_read on public.services;
drop policy if exists videos_read on public.videos;
drop policy if exists schedule_overrides_read on public.schedule_overrides;
drop policy if exists profiles_read_own on public.profiles;
drop policy if exists patients_read on public.patients;
drop policy if exists appointments_read on public.appointments;
drop policy if exists patient_exercises_read on public.patient_exercises;
drop policy if exists exercise_completions_read on public.exercise_completions;
drop policy if exists exercise_reports_read on public.exercise_reports;
drop policy if exists notifications_read on public.notifications;
drop policy if exists consents_read on public.consents;

create policy clinic_settings_read on public.clinic_settings for select to authenticated using (true);
create policy staff_read on public.staff for select to authenticated using (true);
create policy services_read on public.services for select to authenticated using (true);
create policy videos_read on public.videos for select to authenticated using (true);
create policy schedule_overrides_read on public.schedule_overrides for select to authenticated using (true);

create policy profiles_read_own on public.profiles for select to authenticated using (id = auth.uid());
create policy patients_read on public.patients for select to authenticated using (user_id = auth.uid() or public.is_staff());
create policy appointments_read on public.appointments for select to authenticated using (public.is_staff() or patient_id = public.current_patient_id());
create policy patient_exercises_read on public.patient_exercises for select to authenticated using (public.is_staff() or patient_id = public.current_patient_id());
create policy exercise_completions_read on public.exercise_completions for select to authenticated using (
  public.is_staff() or exists (
    select 1 from public.patient_exercises pe
    where pe.id = exercise_completions.patient_exercise_id and pe.patient_id = public.current_patient_id()
  )
);
create policy exercise_reports_read on public.exercise_reports for select to authenticated using (
  public.is_staff() or patient_id = public.current_patient_id()
);
create policy notifications_read on public.notifications for select to authenticated using (
  (audience = 'staff' and public.is_staff()) or (audience = 'patient' and patient_id = public.current_patient_id())
);
create policy consents_read on public.consents for select to authenticated using (
  public.is_staff() or patient_id = public.current_patient_id()
);

-- Tables: remove every default privilege, then allow SELECT only.
revoke all on table
  public.clinic_settings, public.staff, public.patients, public.profiles, public.services, public.videos,
  public.schedule_overrides, public.appointments, public.patient_exercises, public.exercise_completions,
  public.exercise_reports, public.notifications, public.consents
from public, anon, authenticated;

grant select on table
  public.clinic_settings, public.staff, public.patients, public.profiles, public.services, public.videos,
  public.schedule_overrides, public.appointments, public.patient_exercises, public.exercise_completions,
  public.exercise_reports, public.notifications, public.consents
to authenticated;

revoke all on sequence public.exercise_reports_id_seq, public.notifications_id_seq, public.consents_id_seq from public, anon, authenticated;

-- Functions: strip default PUBLIC execute on everything this schema defines,
-- then grant only the intended entry points.
do $$
declare
  f record;
  names text[] := array[
    'epoch_ms','fmt_time_min','fmt_date_short','fmt_date_long','fmt_hold','clinic_now','clinic_today','clinic_minute',
    'clinic_channels','channels_text','current_staff_id','current_patient_id','is_admin','is_therapist','is_staff',
    'handle_new_user','touch_updated_at','sched_for','hhmm_to_min','used_at','has_patient_overlap','free_for',
    'conflict_for_day','expire_holds','run_clinic_automations','patient_json','appointment_json','plan_json',
    'get_clinic_state','public_bootstrap','book_appointment','book_walkin','approve_appointment','reject_appointment',
    'cancel_appointment','reschedule_appointment','confirm_attendance','complete_appointment','miss_appointment',
    'send_manual_reminder','mark_notifications_read','save_my_profile','save_clinical_notes','reassign_patient',
    'save_clinic_settings','save_scheduling_rules','save_reminder_settings','save_schedule_override','reset_schedule_override',
    'save_service','set_service_active','save_video','delete_video','assign_exercise','update_exercise','archive_exercise',
    'remove_exercise','complete_exercise','send_exercise_report'
  ];
begin
  for f in
    select p.oid::regprocedure as sig
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = any (names)
  loop
    execute 'revoke all on function ' || f.sig || ' from public, anon, authenticated';
  end loop;
end $$;

-- RLS helpers must be callable by signed-in users because policies run as them.
grant execute on function public.current_staff_id() to authenticated;
grant execute on function public.current_patient_id() to authenticated;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.is_therapist() to authenticated;
grant execute on function public.is_staff() to authenticated;

-- Login-screen bootstrap is the only function exposed to anonymous visitors.
grant execute on function public.public_bootstrap() to anon, authenticated;

-- Authenticated RPC surface used by the browser.
grant execute on function public.get_clinic_state() to authenticated;
grant execute on function public.run_clinic_automations() to authenticated;
grant execute on function public.book_appointment(text, date, integer, boolean) to authenticated;
grant execute on function public.book_walkin(text, text, text, text, date, integer, text, boolean) to authenticated;
grant execute on function public.approve_appointment(text) to authenticated;
grant execute on function public.reject_appointment(text) to authenticated;
grant execute on function public.cancel_appointment(text, text) to authenticated;
grant execute on function public.reschedule_appointment(text, date, integer, text) to authenticated;
grant execute on function public.confirm_attendance(text) to authenticated;
grant execute on function public.complete_appointment(text) to authenticated;
grant execute on function public.miss_appointment(text) to authenticated;
grant execute on function public.send_manual_reminder(text) to authenticated;
grant execute on function public.mark_notifications_read() to authenticated;
grant execute on function public.save_my_profile(text, text, date, text, text, text) to authenticated;
grant execute on function public.save_clinical_notes(text, text, text) to authenticated;
grant execute on function public.reassign_patient(text, text) to authenticated;
grant execute on function public.save_clinic_settings(text, text, text, text) to authenticated;
grant execute on function public.save_scheduling_rules(time, time, integer, integer) to authenticated;
grant execute on function public.save_reminder_settings(boolean, text, boolean, text, boolean, boolean) to authenticated;
grant execute on function public.save_schedule_override(date, boolean, text, time, time, integer, text) to authenticated;
grant execute on function public.reset_schedule_override(date) to authenticated;
grant execute on function public.save_service(text, text, text, integer, text, text, text, text, boolean) to authenticated;
grant execute on function public.set_service_active(text, boolean) to authenticated;
grant execute on function public.save_video(text, text, text, text, text, text, text, text, text) to authenticated;
grant execute on function public.delete_video(text) to authenticated;
grant execute on function public.assign_exercise(text, text, text, text, text, text) to authenticated;
grant execute on function public.update_exercise(text, text, text, text, text, text) to authenticated;
grant execute on function public.archive_exercise(text) to authenticated;
grant execute on function public.remove_exercise(text) to authenticated;
grant execute on function public.complete_exercise(text) to authenticated;
grant execute on function public.send_exercise_report(text, text) to authenticated;

-- ---------------------------------------------------------------------
-- 14. Demo clinic seed (matches the prototype's sample clinic)
-- ---------------------------------------------------------------------
-- Demo login accounts are NOT created here (auth.users is managed by
-- Supabase Auth). Run supabase/seed-demo-users.mjs afterwards to create them
-- and link them to these seeded staff/patient rows.

insert into public.clinic_settings (id, clinic_name, tagline, address, phone, email, open_time, close_time, beds, hold_minutes, timezone)
values (1, 'PhysioCare Clinic', 'Physical therapy & home rehabilitation', 'Unit 2, 145 Mabini Street, Quezon City',
        '(02) 8555 0142', 'hello@physiocare.demo', '08:00', '17:00', 3, 120, 'Asia/Manila')
on conflict (id) do nothing;

insert into public.staff (id, name, role, title, specialty, email) values
  ('t1', 'Dr. Maya Reyes', 'therapist', 'Physical Therapist', 'Neurologic & stroke rehabilitation', 'maya@physiocare.demo'),
  ('t2', 'Dr. Leo Santos', 'therapist', 'Physical Therapist', 'Musculoskeletal & sports rehabilitation', 'leo@physiocare.demo'),
  ('a1', 'Clara Domingo', 'admin', 'Clinic Administrator', 'Front desk & scheduling', 'admin@physiocare.demo')
on conflict do nothing;

insert into public.patients (id, name, email, phone, dob, sex, address, emergency, therapist_id, condition, notes, joined, consent, consent_at) values
  ('p1', 'Ana Cruz', 'ana@example.com', '0917 555 0142', '1989-04-12', 'Female', '12 Mabini St., Quezon City', 'Miguel Cruz (husband) · 0917 555 0199', 't1', 'Post-stroke rehabilitation — left-sided weakness', 'Prefers morning sessions. Left knee extension lag improving since first visit.', current_date - 40, true, now()),
  ('p2', 'Ben Torres', 'ben@example.com', '0917 555 0102', '1957-09-03', 'Male', 'Quezon City', 'Rosa Torres · 0917 555 0103', 't1', 'Post-stroke gait training', '', current_date - 60, true, now()),
  ('p3', 'Carla Mendoza', 'carla@example.com', '0917 555 0128', '1996-01-22', 'Female', 'Marikina City', 'Lito Mendoza · 0917 555 0129', 't2', 'Sports injury — right ankle sprain', '', current_date - 25, true, now()),
  ('p4', 'Dan Villanueva', 'dan@example.com', '0917 555 0135', '1984-06-18', 'Male', 'Pasig City', 'Joy Villanueva · 0917 555 0136', 't2', 'Chronic low back pain', '', current_date - 30, true, now()),
  ('p5', 'Ella Garcia', 'ella@example.com', '0917 555 0177', '1991-11-05', 'Female', 'Quezon City', 'Paolo Garcia · 0917 555 0178', 't1', 'Shoulder impingement — right shoulder', '', current_date - 18, true, now()),
  ('p6', 'Fe Ramos', 'fe@example.com', '0917 555 0164', '1952-02-27', 'Female', 'Caloocan City', 'Nina Ramos · 0917 555 0165', 't1', 'Post-stroke home program', 'Lives far from the clinic; relies on home exercise videos between visits.', current_date - 52, true, now()),
  ('p7', 'Gino Lim', 'gino@example.com', '0917 555 0188', '1968-08-09', 'Male', 'San Juan City', 'Grace Lim · 0917 555 0189', 't2', 'Knee osteoarthritis — post-surgical rehab', '', current_date - 22, true, now()),
  ('p8', 'Marco Diaz', 'marco@example.com', '0917 555 0151', '1949-12-01', 'Male', 'Quezon City', 'Tess Diaz · 0917 555 0152', 't1', 'Balance & falls prevention', '', current_date - 11, true, now()),
  ('p9', 'Liza Fernandez', 'liza@example.com', '0917 555 0193', '1979-03-30', 'Female', 'Mandaluyong City', 'Ramon Fernandez · 0917 555 0194', 't2', 'Neck pain & tension headaches', '', current_date - 6, true, now())
on conflict do nothing;

insert into public.services (id, name, category, duration, icon, color, description, prep, active, sort_order) values
  ('svc-stroke', 'Stroke rehabilitation', 'Neurologic', 90, 'activity', 'blue', 'Intensive one-on-one therapy for balance, mobility and daily tasks after a stroke, including caregiver coaching.', 'Wear comfortable clothing and bring your home exercise log.', true, 1),
  ('svc-sports', 'Sports injury recovery', 'Musculoskeletal', 60, 'zap', 'green', 'Assessment and guided rehabilitation for sprains, strains and return-to-sport conditioning.', 'Bring supportive shoes and any brace you use.', true, 2),
  ('svc-back', 'Back & neck pain relief', 'Musculoskeletal', 30, 'heart', 'amber', 'Hands-on therapy, posture review and a tailored mobility plan for back and neck pain.', 'Wear loose clothing; bring imaging results if you have them.', true, 3),
  ('svc-surgery', 'Post-surgical rehabilitation', 'Rehabilitation', 60, 'shield', 'purple', 'Structured recovery after orthopedic surgery, paced to your surgeon''s protocol.', 'Bring your surgeon''s referral and rehabilitation protocol.', true, 4),
  ('svc-balance', 'Balance & falls prevention', 'Geriatric', 60, 'compass', 'teal', 'Balance training and home-safety coaching to reduce the risk of falls.', 'Wear flat, non-slip shoes and bring a list of your current medicines.', true, 5)
on conflict do nothing;

insert into public.videos (id, title, category, demo, duration, url, description, instructions, reps, frequency, created_at) values
  ('v1', 'Seated knee extension', 'Lower limb', 'knee', '0:08', '', 'Strengthens the front of the thigh to support safer standing, walking and transfers.', 'Sit tall in a chair with both feet flat. Slowly straighten one knee until your leg is straight, hold for 3 seconds, then lower your foot back down slowly.', '10 reps each leg', 'Twice a day', now() - interval '30 days'),
  ('v2', 'Shoulder flexion raise', 'Upper limb', 'shoulder', '0:08', '', 'Improves shoulder mobility and controlled reaching after injury or stroke.', 'Sit or stand tall. Raise your arm forward and up to a comfortable height, pause for 2 seconds, then lower it slowly.', '10 reps each arm', 'Once a day', now() - interval '28 days'),
  ('v3', 'Ankle pumps', 'Lower limb', 'ankle', '0:08', '', 'Improves ankle movement and circulation, especially after long periods of sitting or lying down.', 'Lie on your back or sit with your legs out. Pull your toes up toward you, then point them away. Move slowly and smoothly.', '15 reps each foot', 'Morning and before bed', now() - interval '26 days'),
  ('v4', 'Seated marching', 'Lower limb', 'march', '0:08', '', 'Trains hip control and standing balance in a safe seated position.', 'Sit tall with both feet flat. Lift one knee toward your chest, lower it slowly, then alternate sides.', '10 lifts each side', 'Twice a day', now() - interval '24 days'),
  ('v5', 'Ball squeeze', 'Upper limb', 'grip', '0:08', '', 'Builds hand and grip strength using a soft therapy ball.', 'Hold a soft ball in your palm. Squeeze firmly for 5 seconds, then relax completely before the next squeeze.', '10 squeezes each hand', 'Three times a day', now() - interval '22 days')
on conflict do nothing;

insert into public.schedule_overrides (date, closed, half_day, open_time, close_time, therapists_on_duty, reason, updated_by) values
  (public.clinic_today() + 4, true, '', '08:00', '17:00', 3, 'Clinic holiday — staff training', 'a1'),
  (public.clinic_today() + 5, false, 'PM', '08:00', '17:00', 3, 'Morning team meeting', 'a1')
on conflict (date) do nothing;

-- Seeded home exercise plans, check-ins and reports.
do $$
declare
  r record;
  v_id text;
  v_today date := public.clinic_today();
  v_base timestamptz := now();
  v_done date;
begin
  for r in
    select * from (values
      ('pe1', 'p1', 'v1', 't1', 5, 'Keep the movement slow and controlled. Stop if you feel sharp knee pain and send me a report.', 'active', 'A little tight behind the knee after the last set, but no sharp pain.', 2),
      ('pe2', 'p1', 'v5', 't1', 3, 'Use the soft green ball from the clinic. Gentle, steady squeezes only.', 'active', '', 0),
      ('pe3', 'p1', 'v3', 't1', 14, 'Use this whenever your ankle feels stiff in the evening.', 'archived', 'Ankle felt much looser in the evenings.', 11),
      ('pe4', 'p2', 'v4', 't1', 6, 'Hold on to the armrests if you feel unsteady.', 'active', '', 0),
      ('pe5', 'p5', 'v2', 't1', 4, 'Only raise to a comfortable height — no pushing through pain.', 'active', 'Could only lift to shoulder height today.', 1),
      ('pe6', 'p6', 'v4', 't1', 7, '', 'active', '', 0),
      ('pe7', 'p7', 'v1', 't2', 3, 'Use a firm chair and keep your back against the backrest.', 'active', '', 0)
    ) as v(id, patient_id, video_id, assigned_by, days_ago, notes, status, report_text, report_days_ago)
  loop
    if exists (select 1 from public.patient_exercises where id = r.id) then continue; end if;
    insert into public.patient_exercises (id, patient_id, video_id, name, instructions, reps, frequency, notes, assigned_by, assigned_at, status, archived_at, created_at)
    select r.id, r.patient_id, r.video_id, v.title, v.instructions, v.reps, v.frequency, r.notes, r.assigned_by,
           v_base - make_interval(days => r.days_ago), r.status,
           case when r.status = 'archived' then v_base - make_interval(days => 2) else null end,
           v_base - make_interval(days => r.days_ago)
    from public.videos v where v.id = r.video_id;

    if r.id = 'pe1' then
      foreach v_done in array array[v_today - 4, v_today - 3, v_today - 2, v_today - 1] loop
        insert into public.exercise_completions (patient_exercise_id, completed_on) values (r.id, v_done) on conflict do nothing;
      end loop;
    elsif r.id = 'pe2' then
      foreach v_done in array array[v_today - 2, v_today - 1] loop
        insert into public.exercise_completions (patient_exercise_id, completed_on) values (r.id, v_done) on conflict do nothing;
      end loop;
    elsif r.id = 'pe3' then
      foreach v_done in array array[v_today - 14, v_today - 13, v_today - 12, v_today - 11, v_today - 10] loop
        insert into public.exercise_completions (patient_exercise_id, completed_on) values (r.id, v_done) on conflict do nothing;
      end loop;
    elsif r.id = 'pe4' then
      insert into public.exercise_completions (patient_exercise_id, completed_on) values (r.id, v_today - 1) on conflict do nothing;
    elsif r.id = 'pe6' then
      foreach v_done in array array[v_today - 2, v_today - 1] loop
        insert into public.exercise_completions (patient_exercise_id, completed_on) values (r.id, v_done) on conflict do nothing;
      end loop;
    elsif r.id = 'pe7' then
      insert into public.exercise_completions (patient_exercise_id, completed_on) values (r.id, v_today - 1) on conflict do nothing;
    end if;

    if r.report_text <> '' then
      insert into public.exercise_reports (patient_exercise_id, patient_id, text, created_at)
      values (r.id, r.patient_id, r.report_text, v_base - make_interval(days => r.report_days_ago));
    end if;
  end loop;
end $$;

-- Seeded appointment history for the demo clinic, relative to the day the
-- seed is first applied. (Rerunning the schema never overwrites existing rows.)
do $$
declare
  s public.clinic_settings%rowtype;
  r record;
  v_today date := public.clinic_today();
  v_base timestamptz := now();
  v_date date;
  v_dur integer;
  v_created timestamptz;
  v_visit timestamptz;
  v_confirmed boolean;
  v_history jsonb;
  v_expires timestamptz;
begin
  select * into s from public.clinic_settings where id = 1;

  for r in
    select * from (values
      ('a1','p1','svc-stroke',-14,540,'Completed','Online',null::boolean,17,''),
      ('a2','p3','svc-sports',-9,600,'Completed','Online',null::boolean,12,''),
      ('a3','p1','svc-stroke',-7,540,'Completed','Online',true,10,''),
      ('a4','p6','svc-stroke',-6,510,'Cancelled','Online',null::boolean,9,'patient'),
      ('a5','p4','svc-back',-5,840,'Completed','Online',null::boolean,8,''),
      ('a6','p7','svc-surgery',-4,900,'Completed','Online',null::boolean,7,''),
      ('a7','p4','svc-back',-4,510,'Expired','Online',null::boolean,5,''),
      ('a8','p1','svc-back',-3,660,'Cancelled','Online',null::boolean,6,'patient'),
      ('a9','p7','svc-surgery',-2,960,'Cancelled','Online',null::boolean,5,'clinic'),
      ('a10','p9','svc-back',-2,480,'Rejected','Online',null::boolean,3,''),
      ('a11','p2','svc-stroke',-1,540,'Completed','Online',null::boolean,4,''),
      ('a12','p5','svc-sports',-1,630,'Completed','Online',null::boolean,4,''),
      ('a13','p3','svc-sports',-1,540,'Missed','Online',false,4,''),
      ('t1','p2','svc-stroke',0,480,'Approved','Walk-in',true,2,''),
      ('t2','p4','svc-back',0,540,'Completed','Walk-in',null::boolean,2,''),
      ('t3','p5','svc-back',0,540,'Approved','Online',true,2,''),
      ('t4','p1','svc-stroke',0,600,'Approved','Online',false,2,''),
      ('t5','p3','svc-sports',0,810,'Pending','Online',null::boolean,2,''),
      ('t6','p7','svc-surgery',0,870,'Approved','Phone',false,2,''),
      ('t7','p6','svc-back',0,930,'Pending','Online',null::boolean,2,''),
      ('t8','p8','svc-balance',0,960,'Approved','Walk-in',true,2,''),
      ('m1','p2','svc-stroke',1,480,'Approved','Online',true,2,''),
      ('m2','p5','svc-sports',1,510,'Approved','Online',null::boolean,2,''),
      ('m3','p6','svc-stroke',1,660,'Approved','Online',null::boolean,2,''),
      ('m4','p1','svc-stroke',1,540,'Approved','Online',null::boolean,2,''),
      ('m5','p4','svc-back',1,570,'Approved','Walk-in',null::boolean,2,''),
      ('m6','p7','svc-surgery',1,780,'Approved','Online',null::boolean,2,''),
      ('m7','p8','svc-back',1,840,'Approved','Phone',null::boolean,2,''),
      ('m8','p9','svc-back',1,900,'Pending','Online',null::boolean,2,''),
      ('n1','p1','svc-stroke',2,540,'Approved','Online',true,2,''),
      ('n2','p2','svc-stroke',2,540,'Approved','Online',null::boolean,2,''),
      ('n3','p4','svc-back',2,600,'Approved','Online',null::boolean,2,''),
      ('n4','p3','svc-sports',2,780,'Approved','Online',null::boolean,2,''),
      ('n5','p7','svc-surgery',2,840,'Approved','Phone',null::boolean,2,''),
      ('n6','p5','svc-back',2,900,'Pending','Online',null::boolean,2,''),
      ('o1','p8','svc-balance',3,540,'Approved','Online',null::boolean,2,''),
      ('o2','p1','svc-back',3,660,'Pending','Online',null::boolean,2,''),
      ('o3','p6','svc-sports',3,840,'Approved','Online',null::boolean,2,''),
      ('q1','p2','svc-stroke',5,780,'Approved','Online',null::boolean,2,''),
      ('q2','p6','svc-sports',5,840,'Approved','Online',null::boolean,2,''),
      ('q3','p7','svc-back',5,930,'Approved','Walk-in',null::boolean,2,''),
      ('r1','p4','svc-surgery',8,540,'Approved','Online',null::boolean,2,''),
      ('r2','p3','svc-sports',8,600,'Approved','Online',null::boolean,2,''),
      ('r3','p1','svc-stroke',8,540,'Approved','Online',null::boolean,2,'')
    ) as v(id, patient_id, service_id, off, start_min, status, source, confirmed, created_days, cancel_by)
  loop
    if exists (select 1 from public.appointments where id = r.id) then continue; end if;

    select duration into v_dur from public.services where id = r.service_id;
    v_date := v_today + r.off;
    v_created := v_base - make_interval(days => r.created_days) + make_interval(days => least(r.off, 0));
    v_visit := (v_date + make_interval(mins => r.start_min + v_dur)) at time zone s.timezone;
    v_confirmed := coalesce(r.confirmed, r.status in ('Approved', 'Completed'));
    v_history := jsonb_build_array(jsonb_build_object('at', public.epoch_ms(v_created),
      'text', case when r.source = 'Online' then 'Requested online' else 'Booked by clinic (' || r.source || ')' end));

    if r.status in ('Approved', 'Completed', 'Missed') then
      v_history := v_history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(v_created + interval '1 hour'), 'text', 'Approved by clinic staff'));
    end if;
    if r.status = 'Completed' then
      v_history := v_history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(v_visit + interval '10 minutes'), 'text', 'Visit completed'));
    elsif r.status = 'Missed' then
      v_history := v_history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(v_visit + interval '15 minutes'), 'text', 'Marked as missed — patient did not arrive'));
    elsif r.status = 'Cancelled' then
      v_history := v_history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(v_created + interval '5 hours'),
        'text', case when r.cancel_by = 'clinic' then 'Cancelled by clinic' else 'Cancelled by patient' end));
    elsif r.status = 'Rejected' then
      v_history := v_history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(v_created + interval '20 minutes'), 'text', 'Rejected by clinic staff — slot was fully booked'));
    elsif r.status = 'Expired' then
      v_history := v_history || jsonb_build_array(jsonb_build_object('at', public.epoch_ms(v_created + make_interval(mins => s.hold_minutes)), 'text', 'Request expired — the held slot was released'));
    end if;

    v_expires := case
      when r.status = 'Pending' then v_base + make_interval(mins => s.hold_minutes)
      when r.status = 'Expired' then v_created + make_interval(mins => s.hold_minutes)
      else null end;

    insert into public.appointments (id, patient_id, service_id, date, start_min, duration, status, source, confirmed, created_at, expires_at, history)
    values (r.id, r.patient_id, r.service_id, v_date, r.start_min, v_dur, r.status, r.source, v_confirmed, v_created, v_expires, v_history)
    on conflict (id) do nothing;
  end loop;

  -- Ana's sample day-before reminder for her visit tomorrow (m4).
  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body, created_at, read)
  select 'patient', 'p1', a.id, 'day-before', 'Email', 'Appointment reminder — tomorrow',
         'Reminder: You have a physical therapy appointment tomorrow, ' || public.fmt_date_long(a.date) || ', at ' || public.fmt_time_min(a.start_min)
         || '. Please arrive 10 minutes early and wear comfortable clothing.', v_base - interval '2 hours', false
  from public.appointments a
  where a.id = 'm4'
    and not exists (select 1 from public.notifications n where n.appointment_id = 'm4' and n.type = 'day-before');

  -- Staff inbox: one request notification for each seeded pending request.
  insert into public.notifications (audience, patient_id, appointment_id, type, channel, title, body, created_at, read)
  select 'staff', a.patient_id, a.id, 'request', 'In-app', 'New appointment request',
         p.name || ' requested ' || sv.name || ' on ' || public.fmt_date_short(a.date) || ' at ' || public.fmt_time_min(a.start_min)
         || '. Held for ' || public.fmt_hold(s.hold_minutes) || '.',
         v_base - make_interval(mins => greatest(0, 18 - ((row_number() over (order by a.date, a.start_min, a.id))::integer - 1) * 2)), false
  from public.appointments a
  join public.patients p on p.id = a.patient_id
  join public.services sv on sv.id = a.service_id
  where a.status = 'Pending'
    and not exists (select 1 from public.notifications n where n.appointment_id = a.id and n.type = 'request')
  order by a.date, a.start_min;
end $$;

-- ---------------------------------------------------------------------
-- 15. Automation schedule (pg_cron)
-- ---------------------------------------------------------------------
-- Expire holds and create due in-app reminders every minute. If pg_cron is not
-- available yet (Dashboard -> Database -> Extensions -> pg_cron), this block
-- only raises a notice; the app also calls run_clinic_automations() on load
-- and while it is open.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    begin
      create extension if not exists pg_cron;
      perform cron.schedule('physiocare-automations', '* * * * *', 'select public.run_clinic_automations();');
    exception when others then
      raise notice 'pg_cron job not scheduled: %', sqlerrm;
    end;
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 15. Backend (service_role) privileges
-- ---------------------------------------------------------------------
-- The secret / service_role key is only ever used from a trusted server
-- (for example supabase/seed-demo-users.mjs) and is never exposed to the
-- browser. Some projects do not grant service_role table privileges by
-- default, so grant them explicitly here (it still bypasses RLS). anon and
-- authenticated are untouched: they keep the read-only, scoped access above.
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant usage on schema public to service_role;
    grant all privileges on all tables in schema public to service_role;
    grant all privileges on all sequences in schema public to service_role;
    grant execute on all functions in schema public to service_role;
    if exists (select 1 from pg_roles where rolname = 'service_role' and not rolbypassrls) then
      begin
        execute 'alter role service_role bypassrls';
      exception when others then
        raise notice 'service_role bypassrls not changed: %', sqlerrm;
      end;
    end if;
  end if;
end $$;

