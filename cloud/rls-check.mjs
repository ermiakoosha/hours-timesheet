#!/usr/bin/env node
// Proves the row-level security actually isolates users, instead of trusting
// that the policy text is present. This is the check that matters: RLS is the
// only thing standing between one person's pay and another's.
//
//   node cloud/rls-check.mjs
//
// Everything runs inside one transaction that is rolled back, so the two test
// users and their rows never persist. Needs SUPABASE_DB_URL (see apply-schema).

import { readFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import pg from "pg";

const here = dirname(fileURLToPath(import.meta.url));
const envPath = join(dirname(here), ".env.local");

const env = existsSync(envPath)
  ? Object.fromEntries(readFileSync(envPath, "utf8").split("\n")
      .map((l) => l.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/))
      .filter(Boolean).map((m) => [m[1], m[2].replace(/^["']|["']$/g, "")]))
  : {};

const url = process.env.SUPABASE_DB_URL || env.SUPABASE_DB_URL;
if (!url) {
  console.error("No SUPABASE_DB_URL. See cloud/SETUP.md, or run apply-schema.mjs for the details.");
  process.exit(2);
}

let failures = 0;
const check = (cond, label, detail = "") => {
  if (cond) console.log(`  ok    ${label}`);
  else { failures++; console.log(`  FAIL  ${label}${detail ? `  ${detail}` : ""}`); }
};

const A = "aaaaaaaa-0000-4000-8000-000000000001";
const B = "bbbbbbbb-0000-4000-8000-000000000002";

const client = new pg.Client({
  connectionString: url,
  ssl: { rejectUnauthorized: false },
  connectionTimeoutMillis: 15000,
});

/** Run a query as a signed-in user, exactly as PostgREST does. */
async function asUser(id, sql, params = []) {
  await client.query("set local role authenticated");
  await client.query(`set local request.jwt.claims = '{"sub":"${id}"}'`);
  const r = await client.query(sql, params);
  await client.query("reset role");
  return r;
}

try {
  await client.connect();
} catch (e) {
  console.error(`Could not connect: ${e.message}`);
  process.exit(1);
}

try {
  await client.query("begin");

  // Two accounts. If this insert fails the auth schema differs from what is
  // expected — say so plainly rather than reporting a false pass.
  try {
    for (const [id, email] of [[A, "a@rls.test"], [B, "b@rls.test"]]) {
      await client.query(
        `insert into auth.users (id, instance_id, aud, role, email, encrypted_password,
                                 created_at, updated_at)
         values ($1, '00000000-0000-0000-0000-000000000000', 'authenticated',
                 'authenticated', $2, '', now(), now())`, [id, email]);
    }
  } catch (e) {
    console.error(`Could not create test users: ${e.message}`);
    console.error("\nThe automated proof cannot run. Test by hand instead: sign in as two");
    console.error("accounts, log a day on each, and confirm neither sees the other's.");
    await client.query("rollback");
    process.exit(1);
  }

  console.log("Isolation between two accounts\n");

  // A writes a day. The signup trigger already made A a settings row.
  await asUser(A, `insert into public.days (user_id, day, note) values ($1, '2026-09-10', 'A only')`, [A]);
  const aSees = await asUser(A, `select note from public.days`);
  check(aSees.rows.length === 1 && aSees.rows[0].note === "A only",
        "A can read the day A wrote", JSON.stringify(aSees.rows));

  const bSees = await asUser(B, `select note from public.days`);
  check(bSees.rows.length === 0,
        "B cannot see A's day at all", `B saw ${bSees.rows.length} row(s)`);

  // B must not be able to write into A's account either.
  let wrote = false;
  try {
    await asUser(B, `insert into public.days (user_id, day, note) values ($1, '2026-09-11', 'forged')`, [A]);
    wrote = true;
  } catch { /* expected: the with-check clause refuses it */ }
  await client.query("reset role");
  check(!wrote, "B cannot write a row into A's account");

  // Nor update or delete one.
  const upd = await asUser(B, `update public.days set note = 'tampered' where user_id = $1 returning 1`, [A]);
  check(upd.rowCount === 0, "B cannot edit A's day", `${upd.rowCount} row(s) changed`);
  const del = await asUser(B, `delete from public.days where user_id = $1 returning 1`, [A]);
  check(del.rowCount === 0, "B cannot delete A's day", `${del.rowCount} row(s) removed`);

  // Settings are per-user too.
  const aSet = await asUser(A, `select user_id from public.settings`);
  check(aSet.rows.length === 1 && aSet.rows[0].user_id === A, "A sees only A's settings");
  const bSet = await asUser(B, `select user_id from public.settings`);
  check(bSet.rows.length === 1 && bSet.rows[0].user_id === B, "B sees only B's settings");

  // And the server, not the client, decides updated_at.
  const t = await asUser(A, `select updated_at from public.days where user_id = $1`, [A]);
  check(t.rows[0]?.updated_at instanceof Date, "the database stamped updated_at itself");

  console.log("\n" + "-".repeat(52));
  if (failures === 0) console.log("Isolation holds. One account cannot reach another's data.");
  else console.log(`${failures} problem(s). Do not open sign-up until these are fixed.`);
  process.exit(failures === 0 ? 0 : 1);
} catch (e) {
  console.error(`\nFailed: ${e.message}`);
  process.exit(1);
} finally {
  // Nothing this script did is kept.
  await client.query("rollback").catch(() => {});
  await client.end().catch(() => {});
}
