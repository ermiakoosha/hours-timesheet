// Checks the site's sync and pay rules against the stand-in server.
//   TZ=America/Toronto node web/site-check.mjs [server]
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import { createApi } from "./site/api.js";
import { createSync } from "./site/sync.js";
import { createModel, parseDuration, segments, dayKey } from "./site/model.js";
const URL_ = process.argv[2] || "http://localhost:8798";
const child = process.argv[2] ? null : spawn("node", [fileURLToPath(new URL("./mock-server.mjs", import.meta.url)), "8798"]);
process.on("exit", () => child?.kill());
if (child) await new Promise((r) => child.stdout.once("data", r));
let ok = 0; const bad = [];
const check = (l, c, d = "") => { c ? ok++ : bad.push(`${l}  ${d}`); if (!c) console.log("  FAIL", l, d); };
const eq = (l, a, b) => check(l, JSON.stringify(a) === JSON.stringify(b), `got ${JSON.stringify(a)}, wanted ${JSON.stringify(b)}`);
const test = (o) => fetch(URL_ + "/_test", { method: "POST", body: JSON.stringify(o) }).then((r) => r.json());
const mem = () => { const m = new Map(); return { getItem: (k) => m.get(k) ?? null, setItem: (k, v) => m.set(k, v), removeItem: (k) => m.delete(k) }; };
const at = (d, h, m = 0) => new Date(2026, 8, d, h, m);

for (const [t, m] of [["3", 180], ["3.5", 210], ["0:36", 36], ["36m", 36], ["3h", 180], ["3h30m", 210], [":45", 45], ["1,5", 90], ["", null], ["abc", null]]) eq(`typing "${t}"`, parseDuration(t), m);
const night = segments(at(10, 22), at(11, 2), 240);
eq("a night is split at midnight", night.map((s) => [s.day, s.worked]), [["2026-09-10", 120], ["2026-09-11", 120]]);
eq("parts always add up", segments(at(10, 20), at(12, 7), 1001).reduce((a, s) => a + s.worked, 0), 1001);

const email = `web-${Date.now()}@example.com`;
async function device(storage = mem()) {
  const api = createApi(URL_, "test", storage); const sync = createSync(api, { storage }); const model = createModel(sync);
  return { api, sync, model, storage, open: () => sync.open(api.user.id, { poll: false }) };
}
const A = await device(); check("signing in never makes an account", await A.api.signIn(email, "correct horse").then(() => false, () => !A.api.user)); await A.api.signUp(email, "correct horse"); check("not a member yet", !(await A.api.isMember()));
check("a code lets you in", await A.api.redeem("HR-TEST")); await A.open();
const B = await device(); await B.api.signIn(email, "correct horse"); await B.open();
const go = async (...d) => { for (const x of d) await x.sync.sync(); };

const clinic = A.model.addJob("Clinic"), site = A.model.addJob("Site");
A.model.setJob(clinic, { rate: 18.55 }); A.model.setJob(site, { cycle: "contract", rate: 60 });
A.model.clockIn(clinic, at(10, 9)); A.model.clockIn(site, at(10, 10)); await go(A, B);
eq("both employers arrive in order", B.model.jobs().map((j) => j.name), ["Clinic", "Site"]);
eq("both timers arrive", B.model.running().length, 2);
A.model.togglePause(clinic, at(10, 11)); A.model.togglePause(clinic, at(10, 11, 30)); await go(A, B);
const w = (await test({})).writes, out = B.model.clockOut(clinic, at(10, 12)); await go(B);
eq("a clock-out is one request", (await test({})).writes, w + 1);
eq("pauses come off", out.worked, 150); await go(A);
check("stopped there, stopped here", !A.model.clock(clinic) && !!A.model.clock(site));
eq("day arrives", A.model.M.workedMinutes(A.model.day(clinic, "2026-09-10")), 150);
out.undo(); await go(B, A); check("undo restarts the clock", !!A.model.clock(clinic));
eq("and takes the day back", A.model.days(clinic).length, 0);
B.model.clockOut(clinic, at(10, 12)); A.model.cancelClock(site); await go(B, A, B);

await test({ down: true });
A.model.setDay(A.model.withHours(A.model.day(clinic, "2026-09-11"), 300)); await go(A);
check("typed hours leave the times blank", !A.model.day(clinic, "2026-09-11").start && !A.model.day(clinic, "2026-09-11").end);
eq("no server: says so", A.sync.status.state, "offline"); eq("and holds the edit", A.sync.status.waiting, 1);
const reopened = await device(A.storage); await reopened.open();
eq("still held after closing the page", reopened.sync.status.waiting, 1); check("still signed in", !!reopened.api.user);
await test({ down: false, expire: true }); await go(reopened, B);
eq("back online with an expired login: sent", reopened.sync.status.state, "synced");
eq("and it arrived", B.model.M.workedMinutes(B.model.day(clinic, "2026-09-11")), 300);

const d = B.model.day(clinic, "2026-09-11"); B.model.setDay({ ...d, note: "one" });
const flight = B.sync.sync(); B.model.setDay({ ...d, note: "two" }); await flight; await go(B, reopened);
eq("an edit made mid-send is the one that lasts", reopened.model.day(clinic, "2026-09-11").note, "two");
await go(reopened, B); const before = (await test({})).rev; await go(reopened, B, reopened);
eq("in agreement, nothing is sent", (await test({})).rev, before);
reopened.model.clearDay(clinic, "2026-09-11"); await go(reopened, B); eq("a cleared day clears there", B.model.days(clinic).length, 1);
// A is a second tab on the same browser, still holding the edit the other tab sent.
await go(A, B); eq("a second tab does not bring it back", [A.model.days(clinic).length, B.model.days(clinic).length], [1, 1]);
eq("pay", B.model.M.summarise(B.model.days(clinic), B.model.job(clinic)).total, 46.38);
// The live line: nobody calls sync() here, the change has to arrive by itself.
const wait = async (ms, f) => { const t = performance.now(); while (performance.now() - t < ms) { if (f()) return performance.now() - t; await new Promise((r) => setTimeout(r, 5)); } return null; };
A.sync.close(); reopened.sync.close(); await B.sync.sync();
const C = await device(); await C.api.signIn(email, "correct horse"); await C.sync.open(C.api.user.id); await B.sync.open(B.api.user.id);
check("both ends are listening", await wait(3000, () => C.sync.live && B.sync.live) !== null);
B.model.clockIn(clinic, at(12, 9)); let took = await wait(3000, () => C.model.clock(clinic));
check("a clock-in shows up within a second", took !== null && took < 1000, `${took} ms`); console.log(`  live clock-in took ${Math.round(took)} ms`);
eq("with the same start time", +C.model.clock(clinic)?.start, +B.model.clock(clinic).start);
await test({ dropLive: true }); await wait(1000, () => !C.sync.live); check("the line is picked up again by itself", await wait(4000, () => C.sync.live && B.sync.live) !== null);
await test({ noLive: true }); await wait(1000, () => !C.sync.live); C.model.cancelClock(clinic);
took = await wait(6000, () => !B.model.clock(clinic)); check("with no live line, the regular check still brings it", took !== null, `${took} ms`);
await test({ noLive: false }); C.sync.close();

// Weekend work counted on Monday. The 13th is a Sunday and the last day of its fortnight.
{ const D = await device(); await D.api.signIn(email, "correct horse"); await D.open(); B.model.setJob(clinic, { periodAnchor: "2026-08-31", cycle: "fortnight" }); const X = B.model.M, sun = "2026-09-13", mon = "2026-09-14", get = (k, m = B.model) => m.day(clinic, k);
  const T = (a) => [{ id: "x", definitionID: "t", name: "Transit", amount: a }]; const put = (k, d, a, b, more = {}) => B.model.setDay({ ...get(k), start: at(d, a), end: at(d, b), workedMinutesOverride: undefined, extras: [], note: "", ...more });
  put(sun, 13, 14, 17, { extras: T(10) }); const w0 = (await test({})).writes; const r = B.model.countOnMonday(clinic, sun); await go(B, D);
  eq("a move is one request", (await test({})).writes, w0 + 1);
  eq("Sunday is empty, there too", [X.hasAnyData(get(sun)), X.hasAnyData(get(sun, D.model))], [false, false]);
  eq("Monday has the hours, times and extras", [X.workedMinutes(get(mon, D.model)), +get(mon).start === +at(14, 14), get(mon).extras[0].amount], [180, true, 10]);
  eq("the note keeps the real day", get(mon).note, "3:00 worked Sun, Sep 13"); check("says it is the next period", r.text.endsWith("in your next period."), r.text);
  B.model.clockIn(clinic, at(14, 9)); B.model.clockOut(clinic, at(14, 12)); eq("clocking in on Monday adds to it, times in order", [X.workedMinutes(get(mon)), get(mon).start.getHours(), get(mon).end.getHours()], [360, 9, 17]);
  put(mon, 14, 9, 12, { extras: T(10), note: "Early" }); put(sun, 13, 14, 16, { extras: T(10) }); const again = B.model.countOnMonday(clinic, sun);
  eq("onto a worked Monday: added", [X.workedMinutes(get(mon)), get(mon).extras.length, get(mon).extras[0].amount, get(mon).note], [300, 1, 20, "Early; 2:00 worked Sun, Sep 13"]);
  again.undo(); eq("undo puts both back", [X.workedMinutes(get(sun)), X.workedMinutes(get(mon)), get(mon).extras[0].amount, get(mon).note], [120, 180, 10, "Early"]);
  B.model.setJob(clinic, { payType: "daily" }); check("paid by the day: refused, nothing changed", !B.model.countOnMonday(clinic, sun).undo && X.workedMinutes(get(sun)) === 120); B.model.setJob(clinic, { payType: "hourly" });
  B.model.clearDay(clinic, sun); put(mon, 14, 9, 12); B.model.clockIn(clinic, at(12, 23)); const one = B.model.clockOutToMonday(clinic, at(13, 2));
  eq("one press while running: clocked out, both days on Monday", [B.model.clock(clinic), X.workedMinutes(get(mon)), X.workedMinutes(get(sun)), X.workedMinutes(get("2026-09-12"))], [null, 360, 0, 0]);
  one.undo(); eq("undo leaves the hours on the days worked", [X.workedMinutes(get(mon)), X.workedMinutes(get(sun)), X.workedMinutes(get("2026-09-12"))], [180, 120, 60]); B.model.clearDay(clinic, "2026-09-12");
  { const o = B.model.addJob("Second"); B.model.clearDay(clinic, mon); const mv = B.model.countOnMonday(o, sun, clinic);
    eq("clocked under the wrong employer: moved to the right one's Monday", [X.workedMinutes(B.model.day(o, mon)), X.workedMinutes(get(sun)), X.workedMinutes(get(mon))], [120, 0, 0]);
    mv.undo(); eq("and undone", [X.workedMinutes(B.model.day(o, mon)), X.workedMinutes(get(sun))], [0, 120]); }
  eq("not on a weekday", B.model.countOnMonday(clinic, mon), null); eq("Saturday goes two days", dayKey(B.model.mondayAfter(get("2026-09-12"))), mon);
  B.model.clearDay(clinic, sun); B.model.clearDay(clinic, mon); await go(B); D.sync.close(); }

// Admin rules, as the stand-in copies them from schema-06.
const boss = await device(), other = await device(); await boss.api.signUp(`boss-${email}`, "correct horse"); await other.api.signUp(`other-${email}`, "correct horse"); await test({ owner: `boss-${email}` });
const no = async (l, f) => { try { await f(); check(l, false, "was allowed"); } catch { check(l, true); } };
eq("owner", await boss.api.rpc("my_role"), "owner"); eq("a member is not an admin", await B.api.rpc("my_role"), "member");
await no("a member can't open the list", () => B.api.rpc("admin_overview"));
const uid = other.api.user.id; await no("a member can't give access", () => B.api.rpc("admin_set_access", { p_user: uid, p_on: true }));
await boss.api.rpc("admin_set_access", { p_user: uid, p_on: true }); check("the owner can", await other.api.isMember());
await boss.api.rpc("admin_set_role", { p_user: uid, p_role: "admin" }); eq("and can make an admin", await other.api.rpc("my_role"), "admin");
await no("an admin can't remove the owner", () => other.api.rpc("admin_set_access", { p_user: boss.api.user.id, p_on: false }));
await no("an admin can't make admins", () => other.api.rpc("admin_set_role", { p_user: B.api.user.id, p_role: "admin" }));
await boss.api.rpc("admin_set_access", { p_user: uid, p_on: false }); check("access removed", !(await other.api.isMember())); check("a code can't undo that", !(await other.api.redeem("HR-TEST")));

await test({ noTable: true }); await go(B); eq("no table yet: says so", B.sync.status.state, "table"); await test({ noTable: false });
await test({ revoke: true }); await go(B); eq("a refused login says so", B.sync.status.state, "lapsed");
child?.kill();
console.log(bad.length ? `${ok} passed, ${bad.length} FAILED` : `${ok} checks passed.`); process.exit(bad.length ? 1 : 0);
