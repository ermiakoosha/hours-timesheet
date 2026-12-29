#!/usr/bin/env node
// Applies cloud/schema.sql to a Supabase project, then verifies the result
// rather than assuming it worked.
//
//   node cloud/apply-schema.mjs                apply, then verify
//   node cloud/apply-schema.mjs --verify-only  just check what is there
//
// Reads SUPABASE_DB_URL from Hours/.env.local. That string carries the database
// password and bypasses row security, so it is migration-only: nothing in the
// app ever uses it, and it belongs in .env.local (gitignored), never in chat.

import { readFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import pg from "pg";

const here = dirname(fileURLToPath(import.meta.url));
const root = dirname(here);
const envPath = join(root, ".env.local");
const schemaPath = join(here, "schema.sql");

const TABLES = ["settings", "days", "periods", "active_clock"];

// --- config ---------------------------------------------------------------

function readEnv() {
  if (!existsSync(envPath)) return {};
  const out = {};
  for (const line of readFileSync(envPath, "utf8").split("\n")) {
    const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/);
    if (m) out[m[1]] = m[2].replace(/^["']|["']$/g, "");
  }
  return out;
}

const env = readEnv();
const url = process.env.SUPABASE_DB_URL || env.SUPABASE_DB_URL;

if (!url) {
  console.error(`
No database connection string found.

Put this in ${envPath} :

  SUPABASE_DB_URL=postgresql://postgres:<password>@<host>:5432/postgres

Supabase -> Project Settings -> Database -> Connection string -> URI.
If it will not connect, use the Session pooler URI instead; the direct one is
IPv6-only on some networks.

That string bypasses row security. Keep it in .env.local, never in chat.
Or skip it entirely: paste cloud/schema.sql into the Supabase SQL editor, then
run this with --verify-only.
`.trim());
  process.exit(2);
}

// --- reporting ------------------------------------------------------------

let failures = 0;
const ok = (label, detail = "") => console.log(`  ok    ${label}${detail ? `  ${detail}` : ""}`);
const bad = (label, detail = "") => { failures++; console.log(`  FAIL  ${label}${detail ? `  ${detail}` : ""}`); };
const check = (cond, label, detail = "") => (cond ? ok(label, detail) : bad(label, detail));

// --- run ------------------------------------------------------------------

const client = new pg.Client({
  connectionString: url,
  ssl: { rejectUnauthorized: false },   // Supabase terminates TLS at the pooler
  connectionTimeoutMillis: 15000,
});

try {
  await client.connect();
} catch (e) {
  console.error(`Could not connect: ${e.message}`);
  console.error("If this is a network/IPv6 error, try the Session pooler URI.");
  process.exit(1);
}

try {
  const verifyOnly = process.argv.includes("--verify-only");

  if (!verifyOnly) {
    console.log("Applying schema.sql ...");
    await client.query(readFileSync(schemaPath, "utf8"));
    console.log("Applied without error.\n");
  } else {
    console.log("Verify only — not applying.\n");
  }

  console.log("Tables");
  const { rows: tables } = await client.query(
    `select c.relname, c.relrowsecurity
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind = 'r' and c.relname = any($1)`, [TABLES]);
  for (const t of TABLES) {
    const row = tables.find((r) => r.relname === t);
    check(Boolean(row), `public.${t} exists`);
    // A policy on a table with RLS switched off protects nothing at all.
    if (row) check(row.relrowsecurity === true, `public.${t} has row level security ON`);
  }

  console.log("\nAccess policies");
  const { rows: policies } = await client.query(
    `select tablename, policyname from pg_policies
      where schemaname = 'public' and tablename = any($1)`, [TABLES]);
  for (const t of TABLES) {
    check(policies.some((p) => p.tablename === t && p.policyname === "own_rows"),
          `public.${t} has the own_rows policy`);
  }

  console.log("\nTriggers keeping updated_at honest");
  const { rows: triggers } = await client.query(
    `select c.relname, t.tgname from pg_trigger t
       join pg_class c on c.oid = t.tgrelid
       join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and not t.tgisinternal`);
  for (const t of TABLES) {
    check(triggers.some((r) => r.relname === t && r.tgname === `touch_${t}`),
          `public.${t} stamps updated_at server-side`);
  }

  console.log("\nAccount lifecycle");
  const { rows: fns } = await client.query(
    `select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = any($1)`,
    [["handle_new_user", "delete_own_account", "touch_updated_at"]]);
  check(fns.some((f) => f.proname === "handle_new_user"), "new accounts get a settings row");
  check(fns.some((f) => f.proname === "delete_own_account"), "people can delete their own account and data");

  const { rows: authTrig } = await client.query(
    `select tgname from pg_trigger where tgname = 'on_auth_user_created' and not tgisinternal`);
  check(authTrig.length === 1, "the sign-up trigger is attached to auth.users");

  console.log("\n" + "-".repeat(52));
  if (failures === 0) {
    console.log("Everything checks out. The database is ready.");
  } else {
    console.log(`${failures} problem(s) found above.`);
  }
  process.exit(failures === 0 ? 0 : 1);
} catch (e) {
  console.error(`\nFailed: ${e.message}`);
  process.exit(1);
} finally {
  await client.end().catch(() => {});
}
