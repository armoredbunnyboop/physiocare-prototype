#!/usr/bin/env node
/* =====================================================================
 * PhysioCare - create / relink the demo login accounts in Supabase
 * =====================================================================
 * Run AFTER supabase/schema.sql has been applied in the SQL Editor.
 *
 *   PowerShell:
 *     $env:SUPABASE_SERVICE_ROLE_KEY = "<your secret / service_role key>"
 *     node supabase/seed-demo-users.mjs
 *     Remove-Item Env:SUPABASE_SERVICE_ROLE_KEY
 *
 *   bash:
 *     SUPABASE_SERVICE_ROLE_KEY="<your secret / service_role key>" node supabase/seed-demo-users.mjs
 *
 * What it does (safe to re-run):
 *   1. Creates the 12 demo auth users (3 staff + 9 seeded patients;
 *      pre-confirmed, password demo123)
 *      flagged with app_metadata.physiocare_provisioned so the signup
 *      trigger does not also create a patient row for them.
 *   2. Links each auth user to its seeded staff / patients row.
 *   3. Upserts the matching profiles row (role + ids) the RLS uses.
 *
 * The service_role / secret key is read from the environment only, is
 * never written to disk and is never printed. NEVER put this key in
 * index.html, in git, or in a browser. The browser only needs the
 * publishable / anon key (already embedded in index.html).
 *
 * Optional env vars:
 *   SUPABASE_URL           defaults to the PhysioCare project URL
 *   DEMO_PASSWORD          defaults to demo123
 * ===================================================================== */

const DEFAULT_URL = 'https://vmmdfqcwibdciuvjzour.supabase.co';
const url = (process.env.SUPABASE_URL || DEFAULT_URL).replace(/\/+$/, '');
const key = (process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SERVICE_KEY || '').trim();
const password = process.env.DEMO_PASSWORD || 'demo123';

if (!key) {
  console.error('Missing SUPABASE_SERVICE_ROLE_KEY.');
  console.error('Set it for this shell only (see the header of this file) and run again.');
  process.exit(1);
}

function jwtRole(token) {
  try {
    const part = token.split('.')[1];
    if (!part) return null;
    const json = Buffer.from(part.replace(/-/g, '+').replace(/_/g, '/'), 'base64').toString('utf8');
    return JSON.parse(json).role || null;
  } catch { return null; }
}
const isSecret = key.startsWith('sb_secret_') || jwtRole(key) === 'service_role';
if (!isSecret) {
  console.error('That key is not a service_role / secret key.');
  console.error('Use the secret key from Dashboard -> Project Settings -> API Keys.');
  console.error('Do NOT use the publishable / anon key here - it cannot create users and the HTML already has it.');
  process.exit(1);
}

const staffAccounts = [
  { table: 'staff', rowId: 't1', email: 'maya@physiocare.demo', name: 'Dr. Maya Reyes', role: 'therapist' },
  { table: 'staff', rowId: 't2', email: 'leo@physiocare.demo', name: 'Dr. Leo Santos', role: 'therapist' },
  { table: 'staff', rowId: 'a1', email: 'admin@physiocare.demo', name: 'Clara Domingo', role: 'admin' }
];
const patientAccounts = [
  ['p1', 'Ana Cruz', 'ana@example.com'],
  ['p2', 'Ben Torres', 'ben@example.com'],
  ['p3', 'Carla Mendoza', 'carla@example.com'],
  ['p4', 'Dan Villanueva', 'dan@example.com'],
  ['p5', 'Ella Garcia', 'ella@example.com'],
  ['p6', 'Fe Ramos', 'fe@example.com'],
  ['p7', 'Gino Lim', 'gino@example.com'],
  ['p8', 'Marco Diaz', 'marco@example.com'],
  ['p9', 'Liza Fernandez', 'liza@example.com']
].map(([rowId, name, email]) => ({ table: 'patients', rowId, email, name, role: 'patient' }));

const accounts = [...staffAccounts, ...patientAccounts];

// New-style secret keys work both as `apikey` and as a bearer token; if a
// project rejects the bearer form, fall back to sending `apikey` only.
const headerModes = [
  { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
  { apikey: key, 'Content-Type': 'application/json' }
];
let headers = headerModes[0];

async function api(method, path, body, extraHeaders) {
  const res = await fetch(url + path, {
    method,
    headers: { ...headers, ...(extraHeaders || {}) },
    body: body === undefined ? undefined : JSON.stringify(body)
  });
  const text = await res.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch { data = text; }
  return { ok: res.ok, status: res.status, data };
}

function describeError(r) {
  if (!r) return 'no response';
  const d = r.data;
  if (!d) return `HTTP ${r.status}`;
  if (typeof d === 'string') return `HTTP ${r.status}: ${d.slice(0, 200)}`;
  return `HTTP ${r.status}: ${d.msg || d.message || d.error_description || d.error || d.hint || JSON.stringify(d).slice(0, 200)}`;
}

class SeedError extends Error {}
function fail(msg) {
  throw new SeedError(msg);
}

async function listAuthUsers() {
  const all = [];
  for (let page = 1; page <= 50; page++) {
    const r = await api('GET', `/auth/v1/admin/users?page=${page}&per_page=200`);
    if (!r.ok) fail('Could not list auth users: ' + describeError(r));
    const users = (r.data && r.data.users) || [];
    all.push(...users);
    if (users.length < 200) break;
  }
  return all;
}

const seededIdsByTable = {
  staff: staffAccounts.map(a => a.rowId).join(','),
  patients: patientAccounts.map(a => a.rowId).join(',')
};

async function linkRow(account, userId) {
  const { table, rowId } = account;
  // Remove stray rows in either table that this auth user may have been
  // linked to (for example by an older version of the sign-up trigger).
  // Seeded demo rows are never touched.
  for (const t of ['staff', 'patients']) {
    const del = await api('DELETE', `/rest/v1/${t}?user_id=eq.${userId}&id=not.in.(${seededIdsByTable[t]})`, undefined, { Prefer: 'return=representation' });
    if (!del.ok) fail(`Could not clean up stray ${t} rows for ${account.email}: ${describeError(del)}`);
  }
  // If this auth user was previously linked to a different seeded row, release it.
  const clear = await api('PATCH', `/rest/v1/${table}?user_id=eq.${userId}&id=neq.${rowId}`, { user_id: null });
  if (!clear.ok) fail(`Could not release an old ${table} link for ${account.email}: ${describeError(clear)}`);
  const upd = await api('PATCH', `/rest/v1/${table}?id=eq.${rowId}`, { user_id: userId }, { Prefer: 'return=representation' });
  if (!upd.ok) fail(`Could not link ${table}.${rowId} to ${account.email}: ${describeError(upd)}\nIs the schema applied and are the demo rows present?`);
  if (!Array.isArray(upd.data) || upd.data.length !== 1) {
    fail(`Seeded row ${table}.${rowId} was not found. Run supabase/schema.sql first (and do not delete the demo rows).`);
  }
  const profile = { id: userId, role: account.role, email: account.email, staff_id: null, patient_id: null };
  if (table === 'staff') profile.staff_id = rowId; else profile.patient_id = rowId;
  const up = await api('POST', '/rest/v1/profiles?on_conflict=id', [profile], { Prefer: 'resolution=merge-duplicates,return=representation' });
  if (!up.ok) fail(`Could not upsert the profile for ${account.email}: ${describeError(up)}`);
  // Make sure the profile points at exactly one row.
  const prof = Array.isArray(up.data) ? up.data[0] : null;
  if (prof && prof.role !== account.role) fail(`Profile role for ${account.email} did not stick (got ${prof.role}).`);
}

async function main() {
  console.log('PhysioCare demo seed -> ' + url);

  // 1. Confirm the schema is installed and the key can read it.
  let probe = await api('GET', '/rest/v1/clinic_settings?id=eq.1&select=id,clinic_name');
  if (!probe.ok && headerModes.length > 1 && (probe.status === 401 || probe.status === 403)) {
    const saved = headers;
    headers = headerModes[1];
    const retry = await api('GET', '/rest/v1/clinic_settings?id=eq.1&select=id,clinic_name');
    if (retry.ok) probe = retry;
    else headers = saved;
  }
  if (!probe.ok) {
    const detail = describeError(probe);
    if (probe.status === 404) fail('The schema is not installed yet. Paste supabase/schema.sql in the Supabase SQL Editor, run it, then run this script again.');
    if (/permission denied for table|42501/i.test(detail)) {
      fail('The service key was accepted, but service_role has no privileges on the PhysioCare tables (' + detail + ').\n' +
        'Fix: open the Supabase SQL Editor and run the "Backend (service_role) privileges" block at the end of supabase/schema.sql\n' +
        '(or simply re-run the whole schema.sql - it is safe to re-run), then run this script again.');
    }
    if (probe.status === 401 || probe.status === 403) {
      fail('Supabase rejected the service key (' + detail + '). Copy the secret key from Project Settings -> API Keys (not the publishable key).');
    }
    fail('Could not read clinic_settings: ' + detail);
  }
  const clinicName = Array.isArray(probe.data) && probe.data[0] ? probe.data[0].clinic_name : '(unknown)';
  console.log('Schema found. Clinic: ' + clinicName);

  // 2. Create or update the auth users.
  let existing = await listAuthUsers();
  const byEmail = new Map(existing.map(u => [String(u.email || '').toLowerCase(), u]));
  const ids = new Map();
  let created = 0, updated = 0;
  for (const a of accounts) {
    const found = byEmail.get(a.email.toLowerCase());
    if (!found) {
      const r = await api('POST', '/auth/v1/admin/users', {
        email: a.email,
        password,
        email_confirm: true,
        app_metadata: { physiocare_provisioned: true, demo: true },
        user_metadata: { full_name: a.name, demo: true }
      });
      if (!r.ok || !r.data || !r.data.id) fail(`Could not create ${a.email}: ${describeError(r)}`);
      ids.set(a.email, r.data.id);
      created++;
    } else {
      const meta = { ...(found.app_metadata || {}), physiocare_provisioned: true, demo: true };
      const r = await api('PUT', `/auth/v1/admin/users/${found.id}`, {
        password,
        email_confirm: true,
        app_metadata: meta,
        user_metadata: { ...(found.user_metadata || {}), full_name: a.name, demo: true }
      });
      if (!r.ok) fail(`Could not update ${a.email}: ${describeError(r)}`);
      ids.set(a.email, found.id);
      updated++;
    }
  }
  console.log(`Auth users ready: ${created} created, ${updated} already existed (password reset to the demo password, email confirmed).`);

  // 3. Link rows + profiles.
  for (const a of accounts) await linkRow(a, ids.get(a.email));

  // 4. Self-check through the public bootstrap RPC.
  const boot = await api('POST', '/rest/v1/rpc/public_bootstrap', {});
  if (!boot.ok) fail('Linked rows, but public_bootstrap failed: ' + describeError(boot));
  const demo = (boot.data && boot.data.demoAccounts) || [];
  const unlinked = demo.filter(d => !d.linked);

  console.log('\nDemo logins (password: ' + password + ')');
  console.log('  PATIENT   ana@example.com        Ana Cruz');
  console.log('  THERAPIST maya@physiocare.demo   Dr. Maya Reyes');
  console.log('  THERAPIST leo@physiocare.demo    Dr. Leo Santos');
  console.log('  ADMIN     admin@physiocare.demo  Clara Domingo');
  console.log('Other seeded patients (ben@, carla@, dan@, ella@, fe@, gino@, marco@, liza@example.com) also work.');
  if (unlinked.length) {
    console.log('\nWARNING: bootstrap reports unlinked demo rows: ' + unlinked.map(d => d.id).join(', '));
  } else {
    console.log('\nAll four one-click demo accounts are linked and ready.');
  }
  console.log('Done. Remember to remove the key from this shell:  Remove-Item Env:SUPABASE_SERVICE_ROLE_KEY');
}

main().catch(err => {
  if (err instanceof SeedError) console.error('\nERROR: ' + err.message);
  else console.error('\nUnexpected error: ' + (err && err.stack ? err.stack : String(err)));
  process.exitCode = 1;
});
