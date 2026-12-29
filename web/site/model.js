// What the rows mean: employers, days, clocks and pay. Same rules as the Mac
// app, so either one can finish what the other started.

import * as M from "./hours-math.js";

const pad = (n) => String(n).padStart(2, "0");
/** Local calendar date. Never through UTC: an evening shift would move a day. */
export const dayKey = (d) => { d = new Date(d); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`; };
export const fromKey = (s) => { const [y, m, d] = s.split("-").map(Number); return new Date(y, m - 1, d); };
export const newId = () => (globalThis.crypto.randomUUID?.() ?? "10000000-1000-4000-8000-100000000000".replace(/[018]/g,
  (c) => (+c ^ crypto.getRandomValues(new Uint8Array(1))[0] & 15 >> +c / 4).toString(16))).toUpperCase();
const iso = (d) => (d ? new Date(d).toISOString() : null);

/** Minutes from "3", "3.5", "3:30", "0:36", "3h", "90m". Same as the Mac. */
export function parseDuration(text) {
  const t = String(text).trim().toLowerCase().replace(/\s/g, "");
  if (!t) return null;
  let m;
  if ((m = t.match(/^(\d+)m$/))) return +m[1];
  if ((m = t.match(/^(\d*)[:h](\d*)m?$/))) return (+m[1] || 0) * 60 + (+m[2] || 0);
  if ((m = t.replace(",", ".").match(/^(\d*\.?\d+|\d+\.)h?$/))) return Math.round(parseFloat(m[1]) * 60);
  return null;
}
export const hm = (min) => `${Math.floor(min / 60)}:${pad(Math.round(min) % 60)}`;

/** Cut a session at each midnight, sharing the worked time out by length. */
export function segments(start, end, worked) {
  if (!(end > start)) return [{ day: dayKey(start), start, end, worked: Math.max(0, worked) }];
  const cuts = [start];
  for (let d = M.addDays(M.startOfDay(start), 1); d < end; d = M.addDays(d, 1)) cuts.push(d);
  cuts.push(end);
  let given = 0;
  return cuts.slice(0, -1).map((from, i) => {
    const to = cuts[i + 1], last = i === cuts.length - 2;
    const w = last ? Math.max(0, worked - given) : Math.round(worked * (to - from) / (end - start));
    given += w;
    return { day: dayKey(from), start: from, end: to, worked: w };
  });
}

export function createModel(sync) {
  const live = (kind) => [...sync.rows.values()].filter((r) => r.kind === kind && !r.deleted_at);
  const get = (kind, id) => { const r = sync.rows.get(`${kind}:${id}`); return r && !r.deleted_at ? r : null; };
  const toDay = (r) => ({ key: r.data.date, jobID: r.data.jobID, date: fromKey(r.data.date),
    start: r.data.start ? new Date(r.data.start) : null, end: r.data.end ? new Date(r.data.end) : null,
    workedMinutesOverride: r.data.worked ?? undefined, extras: r.data.extras ?? [], note: r.data.note ?? "" });
  const dayRow = (d) => {
    const id = `${d.jobID}/${d.key}`;
    return { kind: "day", id, data: M.hasAnyData(d) ? { jobID: d.jobID, date: d.key, start: iso(d.start), end: iso(d.end),
      worked: d.workedMinutesOverride ?? null, extras: d.extras ?? [], note: d.note ?? "" } : null };
  };
  const blank = (jobID, key) => ({ key, jobID, date: fromKey(key), start: null, end: null,
    workedMinutesOverride: undefined, extras: [], note: "" });

  const me = {
    M,
    person: () => ({ yourName: "", ...get("person", "me")?.data }),
    setPerson: (p) => sync.put([{ kind: "person", id: "me", data: { ...me.person(), ...p } }]),

    jobs: ({ archived = false } = {}) => live("job")
      .map((r) => ({ name: "Job", payType: "hourly", rate: 0, currencyCode: "CAD", cycle: "fortnight", extras: [],
        bossEmail: "", colorIndex: 0, sortIndex: 0, archived: false, periodAnchor: dayKey(new Date()), ...r.data, id: r.id, rate: Number(r.data.rate ?? 0) }))
      .filter((j) => archived || !j.archived)
      .sort((a, b) => a.sortIndex - b.sortIndex || a.name.localeCompare(b.name)),
    job: (id) => me.jobs({ archived: true }).find((j) => j.id === id),
    setJob(id, patch) {
      const { id: _, ...data } = { ...me.job(id), ...patch };
      sync.put([{ kind: "job", id, data }]);
    },
    addJob(name) {
      const all = me.jobs({ archived: true }), id = newId(), today = new Date();
      const monday = M.addDays(M.startOfDay(today), -((today.getDay() + 6) % 7));
      sync.put([{ kind: "job", id, data: { name, payType: "hourly", rate: 0, currencyCode: "CAD", periodAnchor: dayKey(monday),
        cycle: "fortnight", extras: [], bossEmail: "", colorIndex: all.length, archived: false,
        sortIndex: Math.max(-1, ...all.map((j) => j.sortIndex)) + 1 } }]);
      return id;
    },
    canDelete: (id) => me.jobs({ archived: true }).length > 1 && !me.days(id).length && !me.clock(id),
    deleteJob: (id) => me.canDelete(id) && sync.put([{ kind: "job", id, data: null }]),

    days: (jobID) => live("day").filter((r) => r.data.jobID === jobID).map(toDay)
      .filter(M.hasAnyData).sort((a, b) => a.date - b.date),
    day: (jobID, key) => { const r = get("day", `${jobID}/${key}`); return r ? toDay(r) : blank(jobID, key); },
    setDay: (d) => sync.put([dayRow(d)]),
    clearDay: (jobID, key) => sync.put([dayRow(blank(jobID, key))]),
    defaults: (job) => (job.extras ?? []).filter((e) => e.onByDefault)
      .map((e) => ({ id: newId(), definitionID: e.id, name: e.name, amount: Number(e.defaultAmount) })),
    /** The Monday a weekend day can be counted on, or null on a weekday. */
    mondayAfter: (d) => (d.date.getDay() % 6 ? null : M.addDays(d.date, d.date.getDay() ? 2 : 1)),
    /** Weekend work billed on its Monday. Adds to what is there, never replaces it,
        and the note keeps the day it was really worked. Same as the Mac. */
    countOnMonday(jobID, key, source = jobID) {
      const from = me.day(source, key), monday = me.mondayAfter(from), job = me.job(jobID); if (!monday || !M.isWorked(from)) return null;
      const id = dayKey(monday), to = me.day(jobID, id), min = M.workedMinutes(from), had = M.isWorked(to);
      const name = (d) => d.toLocaleDateString("en-US", { weekday: "short", month: "short", day: "numeric" });
      if (had && job.payType !== "hourly") return { text: `${name(monday)} already has work. ${job.name} isn't paid by the hour, so moving this would lose a day's pay.` };
      if (M.workedMinutes(to) + min > 1440) return { text: `That would put more than 24 hours on ${name(monday)}.` };
      const gap = from.date.getDay() ? 2 : 1, shift = (d) => { if (!d) return null; const n = new Date(d); n.setDate(n.getDate() + gap); return n; };
      const s = shift(from.start), e = shift(from.end), pick = (f, a, b) => (a && b ? new Date(f(a, b)) : a ?? b);
      const next = { ...to, extras: to.extras.map((x) => ({ ...x })) };
      if (had) Object.assign(next, { workedMinutesOverride: M.workedMinutes(to) + min, start: pick(Math.min, to.start, s), end: pick(Math.max, to.end, e) });
      else { Object.assign(next, { start: s, end: e, workedMinutesOverride: from.workedMinutesOverride }); if (M.workedMinutes(next) !== min) next.workedMinutesOverride = min; }
      const left = blank(source, key);
      for (let x of from.extras) {
        if (source !== jobID) { const mine = (job.extras ?? []).find((e) => e.name.toLowerCase() === x.name.toLowerCase()); if (!mine) { left.extras = [...left.extras, x]; continue; } x = { ...x, definitionID: mine.id }; } const same = next.extras.find((y) => y.definitionID === x.definitionID); if (same) same.amount = M.round2(Number(same.amount) + Number(x.amount)); else next.extras.push(x); }
      next.note = [to.note, from.note, `${hm(min)} worked ${name(from.date)}`].filter(Boolean).join("; ");
      const was = [dayRow(from), dayRow(to)];
      sync.put([dayRow(left), dayRow(next)]);
      const later = job.cycle !== "contract" && +me.period(job, monday).start !== +me.period(job, from.date).start;
      return { text: `${hm(min)} now counts on ${name(monday)}${source === jobID ? "" : ` for ${job.name}`}${later ? ", in your next period" : ""}.`, undo: () => sync.put(was) };
    },
    mondayForRunning(jobID, now = new Date()) {
      const c = me.clock(jobID); return c && (me.mondayAfter({ date: M.startOfDay(c.start) }) ?? me.mondayAfter({ date: M.startOfDay(now) }));
    },
    /** Clocks out and counts the weekend part on Monday. Undo leaves the hours on the day worked. */
    clockOutToMonday(jobID, end = new Date()) {
      const c = me.clock(jobID); if (!c) return null;
      const done = me.clockOut(jobID, end), undos = []; let text = "";
      for (let d = M.startOfDay(c.start); d <= end; d = M.addDays(d, 1)) {
        const r = me.countOnMonday(jobID, dayKey(d)); if (r) { text = r.text; if (r.undo) undos.unshift(r.undo); }
      }
      return { worked: done.worked, text, undo: undos.length ? () => undos.forEach((u) => u()) : null };
    },
    /** Typed hours are what the day pays. Blank times stay blank. */
    withHours(d, minutes) {
      if (minutes == null) return { ...d, workedMinutesOverride: undefined };
      return { ...d, workedMinutesOverride: M.spanMinutes(d) === minutes ? undefined : minutes };
    },

    // ---- clocks ---------------------------------------------------------
    clock(jobID) {
      const r = get("clock", jobID);
      return r && { jobID, start: new Date(r.data.startedAt), banked: r.data.bankedPauseSeconds ?? 0,
        paused: r.data.pausedSince ? new Date(r.data.pausedSince) : null };
    },
    running: () => me.jobs({ archived: true }).map((j) => me.clock(j.id)).filter(Boolean),
    pausedSec: (c, now = Date.now()) => c.banked + (c.paused ? Math.max(0, Math.floor((now - c.paused) / 1000)) : 0),
    workedSec: (c, now = Date.now()) => Math.max(0, Math.floor((now - c.start) / 1000) - me.pausedSec(c, now)),
    putClock: (c) => sync.put([{ kind: "clock", id: c.jobID, data: { startedAt: iso(c.start),
      bankedPauseSeconds: Math.round(c.banked), pausedSince: iso(c.paused) } }]),
    clockIn: (jobID, start = new Date()) => { if (!me.clock(jobID)) me.putClock({ jobID, start, banked: 0, paused: null }); },
    togglePause(jobID, now = new Date()) {
      const c = me.clock(jobID); if (!c) return;
      me.putClock(c.paused ? { ...c, banked: me.pausedSec(c, +now), paused: null } : { ...c, paused: now });
    },
    /** Moves the start. Refused if it would make the pauses longer than the session. */
    setStart(jobID, start, now = Date.now()) {
      const c = me.clock(jobID); if (!c) return false;
      const at = new Date(Math.min(+start, now));
      if ((now - at) / 1000 < me.pausedSec(c, now)) return false;
      me.putClock({ ...c, start: at }); return true;
    },
    setWorked(jobID, minutes, now = Date.now()) {
      const c = me.clock(jobID); if (c) me.putClock({ ...c, start: new Date(now - (minutes * 60 + me.pausedSec(c, now)) * 1000) });
    },
    cancelClock: (jobID) => sync.put([{ kind: "clock", id: jobID, data: null }]),
    /** The day and the stopped clock are one change, so neither can arrive alone. */
    clockOut(jobID, end = new Date()) {
      const c = me.clock(jobID); if (!c) return null;
      const worked = Math.round(me.workedSec(c, +end) / 60);
      const parts = segments(c.start, end, worked), changes = [];
      for (const p of parts) {
        if (p.worked <= 0 && parts.length > 1) continue;
        const had = get("day", `${jobID}/${p.day}`);
        const d = had ? toDay(had) : { ...blank(jobID, p.day), extras: me.defaults(me.job(jobID)) };
        const span = Math.round((p.end - p.start) / 60000);
        const next = M.isWorked(d)
          ? { ...d, start: new Date(Math.min(d.start ?? p.start, p.start)), end: new Date(Math.max(d.end ?? p.end, p.end)), workedMinutesOverride: M.workedMinutes(d) + p.worked }
          : { ...d, start: p.start, end: p.end, workedMinutesOverride: p.worked === span && parts.length === 1 ? undefined : p.worked };
        const row = dayRow(next);
        // A session too short to round to a minute still leaves its times.
        changes.push(row);
      }
      const undo = [...changes.map((r) => ({ kind: "day", id: r.id, data: get("day", r.id)?.data ?? null })),
                    { kind: "clock", id: jobID, data: get("clock", jobID).data }];
      sync.put([...changes, { kind: "clock", id: jobID, data: null }]);
      return { worked, undo: () => sync.put(undo) };
    },

    // ---- periods --------------------------------------------------------
    /** The stretch being billed: a fortnight, or everything for a contract. */
    period(job, at = new Date()) {
      if (job.cycle !== "contract") return M.periodContaining(at, fromKey(job.periodAnchor));
      const c = me.clock(job.id), today = M.startOfDay(new Date());
      const all = [...me.days(job.id).map((d) => +d.date), +today, ...(c ? [+M.startOfDay(c.start)] : [])];
      return { start: new Date(Math.min(...all)), end: new Date(Math.max(...all)) };
    },
    recorded: (job, p) => me.days(job.id).filter((d) => d.date >= p.start && d.date <= p.end),
    /** Rows to show: all fourteen, or for a contract only what exists, newest first. */
    grid(job, p) {
      if (job.cycle !== "contract") return M.periodDays(p).map((d) => me.day(job.id, dayKey(d)));
      const c = me.clock(job.id);
      const keys = new Set([...me.recorded(job, p).map((d) => d.key), dayKey(new Date()), ...(c ? [dayKey(c.start)] : [])]);
      return [...keys].sort().reverse().map((k) => me.day(job.id, k));
    },
    summary(job, p) {
      const s = M.summarise(me.recorded(job, p), job), c = me.clock(job.id);
      let liveMin = 0, livePay = 0;
      if (c && M.startOfDay(c.start) >= p.start && M.startOfDay(c.start) <= p.end) {
        liveMin = Math.floor(me.workedSec(c) / 60);
        livePay = me.livePay(job, c);
      }
      return { ...s, liveMinutes: s.workedMinutes + liveMin, liveTotal: s.total + livePay };
    },
    livePay(job, c) {
      const min = me.workedSec(c) / 60;
      if (job.payType === "hourly") return job.rate * min / 60;
      const d = me.day(job.id, dayKey(c.start));
      return M.isWorked(d) || min < 1 ? 0 : M.basePay({ ...d, workedMinutesOverride: min }, job);
    },
    stamp: (job, p) => get("period", `${job.id}/${dayKey(p.start)}`)?.data ?? {},
    setStamp: (job, p, patch) => sync.put([{ kind: "period", id: `${job.id}/${dayKey(p.start)}`,
      data: { jobID: job.id, start: dayKey(p.start), sentAt: null, lastExportedAt: null, ...me.stamp(job, p), ...patch } }]),
  };
  return me;
}
