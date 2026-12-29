// Proves one signed-in account cannot reach another's data, using nothing but
// the public key — exactly the access a stranger with the website has.
//
// Creates two throwaway accounts, exercises them, then deletes both.
import { readFileSync } from "node:fs";

const cfg = Object.fromEntries(readFileSync(new URL("../.env.local", import.meta.url), "utf8")
  .split("\n").map(l => l.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/)).filter(Boolean)
  .map(m => [m[1], m[2].trim()]));
const URL_ = cfg.PUBLIC_SUPABASE_URL, KEY = cfg.PUBLIC_SUPABASE_ANON_KEY;
const CODE = "HR-REPLACE-ME";

let passed = 0; const failures = [];
const check = (l, ok, d = "") => { if (ok) { passed++; console.log(`  ok    ${l}`); }
  else { failures.push(l); console.log(`  FAIL  ${l}${d ? `  — ${d}` : ""}`); } };

const rnd = () => Math.random().toString(36).slice(2, 10);
async function api(path, { token, ...init } = {}) {
  const res = await fetch(`${URL_}${path}`, { ...init,
    headers: { apikey: KEY, Authorization: `Bearer ${token ?? KEY}`,
               "Content-Type": "application/json", ...(init.headers ?? {}) } });
  const text = await res.text();
  let body; try { body = JSON.parse(text); } catch { body = text; }
  return { status: res.status, body };
}

async function signUp() {
  const email = `hours-test-${rnd()}@example.com`;
  const r = await api("/auth/v1/signup", { method: "POST",
    body: JSON.stringify({ email, password: `Pw-${rnd()}${rnd()}` }) });
  if (!r.body?.access_token) throw new Error(`signup failed: ${JSON.stringify(r.body).slice(0, 200)}`);
  return { email, token: r.body.access_token, id: r.body.user.id };
}

console.log("Two real accounts, public key only\n");
let A, B;
try { A = await signUp(); B = await signUp(); }
catch (e) { console.error(`Could not create test accounts: ${e.message}`); process.exit(1); }
check("two accounts created", Boolean(A.id && B.id));
check("they are different people", A.id !== B.id);

// Before redeeming a code, a signed-in stranger must get nothing.
const preRead = await api("/rest/v1/days?select=*", { token: B.token });
check("a signed-in non-member reads nothing", Array.isArray(preRead.body) && preRead.body.length === 0);
const preWrite = await api("/rest/v1/days", { token: B.token, method: "POST",
  body: JSON.stringify({ user_id: B.id, day: "2026-09-10", note: "no code" }) });
check("and cannot write without an invite code", preWrite.status >= 400, `HTTP ${preWrite.status}`);

// A redeems and becomes a member.
const redeemA = await api("/rest/v1/rpc/redeem_invite", { token: A.token,
  method: "POST", body: JSON.stringify({ p_code: CODE }) });
check("a valid code grants membership", redeemA.body === true, JSON.stringify(redeemA.body));
const bad = await api("/rest/v1/rpc/redeem_invite", { token: B.token,
  method: "POST", body: JSON.stringify({ p_code: "HR-NOTAREALCODE" }) });
check("a wrong code is refused", bad.body === false);

// A writes a day.
const wrote = await api("/rest/v1/days", { token: A.token, method: "POST",
  headers: { Prefer: "return=representation" },
  body: JSON.stringify({ user_id: A.id, day: "2026-09-10", note: "A private", worked_minutes_override: 300 }) });
check("a member can write their own day", wrote.status < 300, `HTTP ${wrote.status} ${JSON.stringify(wrote.body).slice(0,120)}`);
const aRead = await api("/rest/v1/days?select=note", { token: A.token });
check("and read it back", aRead.body?.[0]?.note === "A private");

// B becomes a member too — membership must not mean seeing everything.
const redeemB = await api("/rest/v1/rpc/redeem_invite", { token: B.token,
  method: "POST", body: JSON.stringify({ p_code: CODE }) });
check("B can also join with the code", redeemB.body === true);

const bRead = await api("/rest/v1/days?select=*", { token: B.token });
check("B still cannot see A's day", Array.isArray(bRead.body) && bRead.body.length === 0,
      `B saw ${JSON.stringify(bRead.body).slice(0, 160)}`);

const forge = await api("/rest/v1/days", { token: B.token, method: "POST",
  body: JSON.stringify({ user_id: A.id, day: "2026-09-11", note: "forged" }) });
check("B cannot write into A's account", forge.status >= 400, `HTTP ${forge.status}`);

const tamper = await api(`/rest/v1/days?user_id=eq.${A.id}`, { token: B.token, method: "PATCH",
  headers: { Prefer: "return=representation" }, body: JSON.stringify({ note: "tampered" }) });
check("B cannot edit A's day", !(Array.isArray(tamper.body) && tamper.body.length));

const wipe = await api(`/rest/v1/days?user_id=eq.${A.id}`, { token: B.token, method: "DELETE",
  headers: { Prefer: "return=representation" } });
check("B cannot delete A's day", !(Array.isArray(wipe.body) && wipe.body.length));

const aStill = await api("/rest/v1/days?select=note", { token: A.token });
check("A's day survived all of that untouched", aStill.body?.[0]?.note === "A private");

const codes = await api("/rest/v1/invite_codes?select=code", { token: A.token });
check("a member cannot list the invite codes", Array.isArray(codes.body) && codes.body.length === 0);

const settings = await api("/rest/v1/settings?select=user_id", { token: A.token });
check("A gets exactly one settings row, their own",
      settings.body?.length === 1 && settings.body[0].user_id === A.id);

// Clean up after ourselves.
for (const u of [A, B]) await api("/rest/v1/rpc/delete_own_account", { token: u.token, method: "POST" });
const gone = await api("/rest/v1/days?select=note", { token: A.token });
check("deleting an account removes its data", !(Array.isArray(gone.body) && gone.body.length));

console.log("\n" + "-".repeat(52));
if (!failures.length) console.log(`${passed} checks passed. One account cannot reach another's.`);
else { console.log(`${passed} passed, ${failures.length} FAILED`); failures.forEach(f => console.log("  · " + f)); }
process.exit(failures.length ? 1 : 0);
