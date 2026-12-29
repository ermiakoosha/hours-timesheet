import { SUPABASE_URL, SUPABASE_ANON_KEY } from "./config.js";
import * as M from "./hours-math.js";
import * as X from "./exports.js";
import { downloadPNG } from "./png.js";
import { createApi, LoginRejected, Unreachable } from "./api.js";
import { createSync } from "./sync.js";
import { createModel, dayKey, fromKey, hm, newId, parseDuration } from "./model.js";
import { createDigits } from "./digits.js";
import { createScene } from "./scene.js";
import { LOOKS, picture } from "./looks.js";

const $ = (id) => document.getElementById(id);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
const set = (el, text) => { if (el.textContent !== text) el.textContent = text; };
const calm = matchMedia("(prefers-reduced-motion: reduce)");
const phone = matchMedia("(max-width: 820px)");
let look = LOOKS[document.documentElement.dataset.look] ?? LOOKS.sky, COLORS = look.jobs;
const colorOf = (job) => COLORS[((job.colorIndex % 6) + 6) % 6];
const css = (c) => `rgb(${c.map((x) => Math.round(x * 255)).join(" ")})`;

const api = createApi(SUPABASE_URL, SUPABASE_ANON_KEY);
const sync = createSync(api, { onChange: () => changed(), onStatus: (s) => showStatus(s) });
const model = createModel(sync);

const fmt = (o) => { const f = new Intl.DateTimeFormat(undefined, o); return (d) => f.format(d); };
const fDay = fmt({ weekday: "short", day: "numeric", month: "short" }), fLong = fmt({ weekday: "long", day: "numeric", month: "long" });
const fMon = fmt({ day: "numeric", month: "short" }), fTime = fmt({ hour: "numeric", minute: "2-digit" });
const fWeek = fmt({ weekday: "short" });
const cashes = {};
const cash = (v, code = "CAD") => {
  try { return (cashes[code] ??= new Intl.NumberFormat(undefined, { style: "currency", currency: code, currencyDisplay: "narrowSymbol" })).format(v); }
  catch { return `${Number(v).toFixed(2)} ${code}`; }
};
const PER = { hourly: "an hour", daily: "a day", monthly: "a month" };
const store = { get: (k) => { try { return localStorage.getItem("hours." + k); } catch { return null; } }, set: (k, v) => { try { localStorage.setItem("hours." + k, v); } catch { /* private window */ } } };

let today = M.startOfDay(new Date());
const indexOf = (d) => M.dayDiff(today, d), dateOf = (n) => M.addDays(today, n);
const hourOf = (d) => (d - M.startOfDay(d)) / 3600000;

let view = "now", chosen = store.get("job"), at = null;   // at: a date inside the period shown
let jobs = [], job = null, booted = false;

// ---------------------------------------------------------------------------
// The coil

let scene = null;
try { scene = createScene($("sky")); } catch (e) { console.warn("No 3D here, carrying on without it.", e); }
const S = scene?.S ?? { focus: 0, morph: 0, dial: {} };
S.look = look.scene;
S.weekend = (n) => dateOf(n).getDay() % 6 === 0;
const fly = { to: 0, v: 0, min: 0, snapAt: 0, down: null };
let dayMarks = [], landedView = false, lastInput = 0, tweens = [];

function tween(ms, step, done) {
  if (calm.matches || document.hidden) { step(1); done?.(); return; }
  const t = { t0: performance.now(), ms, step, done }; tweens.push(t); return t;
}
const ease = (t) => t < .5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
const easeOut = (t) => 1 - Math.pow(1 - t, 4);

/** Everything worked, as marks on the coil. Rebuilt when hours change. */
function marks() {
  const out = [];
  const lanes = new Map(jobs.map((j, i) => [j.id, i]));
  for (const j of jobs) for (const d of model.days(j.id)) {
    const w = M.workedMinutes(d) / 60; if (!w) continue;
    const a = d.start ? hourOf(d.start) : 10, span = d.start && d.end ? M.spanMinutes(d) / 60 : w;
    out.push({ n: indexOf(d.date), a, b: Math.min(24, a + Math.max(span, .1)), worked: w, lane: lanes.get(j.id), color: colorOf(j), job: j.id, key: d.key });
  }
  return out.sort((a, b) => a.n - b.n);
}
function liveMarks(now) {
  const out = [];
  jobs.forEach((j, lane) => {
    const c = model.clock(j.id); if (!c) return;
    const end = c.paused ?? now;
    for (let d = M.startOfDay(c.start); d <= end; d = M.addDays(d, 1)) {
      const next = M.addDays(d, 1), a = d < c.start ? hourOf(c.start) : 0, b = next < end ? 24 : hourOf(end);
      out.push({ n: indexOf(d), a: Math.min(a, 23.9), b: Math.max(b, a + .12), lane, color: colorOf(j), job: j.id, still: !!c.paused || next < end, key: dayKey(d) });
    }
  });
  return out;
}

function layout() {
  const r = $("dial").getBoundingClientRect();
  if (r.width) S.dial = { x: r.left + r.width / 2, y: r.top + r.height / 2, r: r.width / 2 * .86 };
  // On a wide screen the past swings away to the right. On a phone, up and over.
  S.sweep = phone.matches ? [.62, .785] : [.985, .17]; S.bend = phone.matches ? .05 : .072;
  document.documentElement.style.setProperty("--dock", `${$("dock").offsetHeight || 100}px`);
  dirty = true;
}
addEventListener("resize", () => { layout(); if (view === "book" && !landedView) return; measureRows(); });

let dirty = true, prev = 0, slow = 0, pace = 1, frames = 0, lastDraw = 0, second = -1;
function loop(now) { requestAnimationFrame(loop); frame(now); }
function frame(now) {
  const dt = Math.min(.05, (now - prev) / 1000 || .016); prev = now;
  if (document.hidden) return;

  for (const t of [...tweens]) { const k = Math.min(1, (now - t.t0) / t.ms); t.step(k); if (k === 1) { tweens.splice(tweens.indexOf(t), 1); t.done?.(); } }

  const s = Math.floor(Date.now() / 1000);
  if (s !== second) { second = s; tick(); }

  // Flying: the wheel and the finger set where to go, this gets there.
  if (!fly.down && fly.snapAt && now > fly.snapAt) { fly.to = Math.round(fly.to); fly.snapAt = 0; }
  const gap = fly.to - S.focus;
  if (Math.abs(gap) > .0005) { S.focus += calm.matches ? gap : gap * (1 - Math.exp(-dt * (fly.down ? 22 : 7))); if (Math.abs(fly.to - S.focus) < .001) S.focus = fly.to; showDial(); }
  S.px += ((fly.mx ?? 0) - S.px) * (1 - Math.exp(-dt * 3)); S.py += ((fly.my ?? 0) - S.py) * (1 - Math.exp(-dt * 3));
  S.wave += dt; S.burst += dt;

  if (!scene) return;
  const moving = tweens.length || Math.abs(gap) > .0005 || S.wave < 2.6 || S.burst < 2.2 || now - lastInput < 1500;
  // Full speed only while something is happening; a quiet page should not warm the laptop.
  const every = calm.matches ? (dirty || moving ? 0 : 20000) : moving ? 0 : landedView ? 90 : S.live?.length ? 24 : 40;
  if (!dirty && now - lastDraw < every) return;
  if (moving && lastDraw && now - lastDraw < 200) {
    slow += now - lastDraw > 26 ? 1 : -.5; frames++;
    if (slow > 24 && pace > .5) { pace = Math.max(.5, pace * .8); slow = 0; } slow = Math.max(0, slow);
  }
  // Less detail only while things fly past on a slow machine; full detail
  // again the moment they settle, which is when anyone looks closely.
  scene.quality = moving ? pace : 1;
  lastDraw = now; dirty = false;
  const d = new Date(); S.hour = +(new URLSearchParams(location.search).get("hour") ?? hourOf(d)); S.now = 0;
  S.live = landedView ? [] : gated ? S.live : liveMarks(d).map((t) => ({ ...t, row: rowOf(t) }));
  S.tubes = landedView ? [] : dayMarks;
  S.quiet = S.morph;
  scene.draw(calm.matches ? 40 : now / 1000);
}

function shock(color, size = 1) { S.wave = 0; S.waveSize = calm.matches ? 0 : size; S.waveColor = color; }

// ---------------------------------------------------------------------------
// The clock view

const big = createDigits($("big"), { weight: 8, small: 0 });
const bigSec = createDigits($("big"), { weight: 8, small: 2 });
const [plainSvg, secSvg] = $("big").children;
let editingStart = false;

function focusDay() { return Math.round(S.focus); }
function tick() {
  const t = M.startOfDay(new Date());
  if (+t !== +today) { today = t; changed(); }
  if (!booted) return;
  showDial(); showDock(); showTally(); if (view === "book") { showLiveRow(); showMini(); }
}

/** For a past day, the chosen employer, or whichever one that day belongs to. */
function dialJob(key) {
  if (!job) return null;
  if (M.hasAnyData(model.day(job.id, key)) || model.clock(job.id)) return job;
  return jobs.find((j) => M.hasAnyData(model.day(j.id, key))) ?? job;
}
let dialShape = "";
function showDial() {
  if (!job || !booted) return;
  if (editingStart && (focusDay() !== 0 || job.id !== $("meta").dataset.job || !model.clock(job.id))) return closeTime();
  const n = focusDay(), key = dayKey(dateOf(n)), c = n === 0 ? model.clock(job.id) : null, j = n === 0 ? job : dialJob(key), d = model.day(j.id, key);
  const col = css(colorOf(j));
  const when = `<i style="--c:${col}"></i>${esc(j.name)}, ${n === 0 ? "today" : n === -1 ? "yesterday" : esc(fDay(dateOf(n)))}`;
  if ($("when").dataset.h !== when) { $("when").innerHTML = when; $("when").dataset.h = when; }
  let text, shape;
  if (c) {
    const s = model.workedSec(c);
    text = `${Math.floor(s / 3600)}:${String(Math.floor(s / 60) % 60).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
    set($("pay"), j.payType === "hourly" ? cash(model.livePay(j, c), j.currencyCode) : `${cash(j.rate, j.currencyCode)} ${PER[j.payType]}`);
    shape = `run ${c.start.getTime()} ${!!c.paused}`;
  } else {
    text = hm(M.workedMinutes(d));
    set($("pay"), M.hasAnyData(d) ? cash(M.dayTotal(d, j), j.currencyCode) : n === 0 ? "Nothing yet today" : "No hours");
    shape = `day ${key} ${j.id} ${+d.start} ${+d.end} ${d.workedMinutesOverride}`;
  }
  secSvg.style.display = c ? "" : "none"; plainSvg.style.display = c ? "none" : "";
  (c ? bigSec : big).set(text); set($("bigText"), c ? text.slice(0, -3) : text);
  if (shape !== dialShape && !editingStart) {
    dialShape = shape;
    if (c) {
      const label = M.dayDiff(c.start, new Date()) ? `${M.dayDiff(c.start, new Date()) < 7 ? fWeek(c.start) : fMon(c.start)} ${fTime(c.start)}` : fTime(c.start);
      $("meta").innerHTML = `<span>${c.paused ? "Paused, since" : "Since"} ${esc(label)}</span><button class="line" data-a="start">Change time</button><button data-a="discard">Discard</button>${model.mondayForRunning(job.id) ? `<button data-a="outmonday" title="Clock out now and bill this work on Monday">Clock out onto Monday</button>` : ""}`;
    } else {
      const times = d.start && d.end ? `${fTime(d.start)} to ${fTime(d.end)}` : "";
      $("meta").innerHTML = `${times ? `<span>${esc(times)}</span>` : ""}<button data-a="edit">${M.hasAnyData(d) ? "Edit" : "Add hours"}</button>${M.isWorked(d) && model.mondayAfter(d) ? `<button data-a="monday" title="Bill this work on Monday instead">Count on Monday</button>` : ""}${n ? `<button data-a="today">Today</button>` : ""}`;
    }
  }
}
$("meta").onclick = (e) => {
  const a = e.target.closest("button")?.dataset.a; if (!a) return;
  if (a === "today") goDay(0);
  if (a === "monday") { const key = dayKey(dateOf(focusDay())); toMonday(model.day((focusDay() ? dialJob(key) : job).id, key)); }
  if (a === "outmonday") clockOut(job, true);
  if (a === "edit") { const key = dayKey(dateOf(focusDay())); choose((focusDay() ? dialJob(key) : job).id); openBook(key); }
  if (a === "discard") {
    const c = model.clock(job.id); model.cancelClock(job.id);
    toast("Timer discarded.", "Undo", () => model.putClock(c));
  }
  if (a === "start") openTime();
  if (a === "less" || a === "more") nudge(a === "more" ? 5 : -5);
  if (a === "save") saveTime();
  if (a === "close") closeTime();
};

// Changing a running clock: when it started, or how much is done. They are two
// ways of saying one thing, so moving either moves the other.
function clickTime() {
  if (focusDay() !== 0 || !job) return;
  if (model.clock(job.id)) { if (!editingStart) openTime(); } else openBook(dayKey(today));
}
const field = (n) => $("meta").querySelector(`[name="${n}"]`);
let timeWas = "";
const localTime = (d) => new Date(d - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
function openTime() {
  const c = model.clock(job.id); if (!c) return;
  editingStart = true; $("meta").dataset.job = job.id; $("meta").classList.add("edit");
  $("meta").innerHTML = `<label>Started<input name="start" type="datetime-local"></label>
    <label>Worked<input name="worked" inputmode="text" autocomplete="off" aria-describedby="bigText"></label>
    <p><button data-a="less">5 min less</button><button data-a="more">5 min more</button></p>
    <p><button data-a="close">Cancel</button><button class="solid" data-a="save">Save</button></p>`;
  fillTime(c.start); field("worked").focus(); field("worked").select();
}
/** Shows a start, and the hours it comes to. */
function fillTime(start) {
  const c = model.clock($("meta").dataset.job); if (!c) return closeTime();
  field("start").value = localTime(start);
  field("worked").value = hm(Math.floor(model.workedSec({ ...c, start }) / 60));
  $("meta").dataset.at = +start; timeWas = `${field("start").value} ${field("worked").value}`;
}
/** What the two boxes now say, as a start. Null if it makes no sense. */
function readTime() {
  const c = model.clock($("meta").dataset.job); if (!c) return null;
  const [s, w] = [field("start").value, field("worked").value];
  if (`${s} ${w}` === timeWas) return new Date(+$("meta").dataset.at);
  if (w !== timeWas.split(" ")[1]) { const m = parseDuration(w); return m == null ? null : new Date(Date.now() - (m * 60 + model.pausedSec(c)) * 1000); }
  const at = new Date(s); return isNaN(at) ? null : at;
}
function badTime(at) {
  const c = model.clock($("meta").dataset.job);
  if (!at) return "Type the hours like 2:15 or 2.25.";
  if (+at > Date.now()) return "That start is later than now.";
  if (Date.now() - at > 24 * 3600e3 * 7) return "That is more than a week. Check the start.";
  if (c && Math.floor((Date.now() - at) / 1000) < model.pausedSec(c)) return "That start is later than the breaks you took.";
}
function nudge(min) {
  const at = readTime(), to = at && new Date(+at - min * 60000), bad = badTime(to);
  if (bad) toast(min < 0 && at && !badTime(at) ? "There is not that much to take off." : bad); else fillTime(to);
}
function saveTime() {
  const id = $("meta").dataset.job, c = model.clock(id); if (!c) return closeTime();
  const at = readTime(); if (at && Math.abs(at - c.start) < 1000) return closeTime();
  const bad = badTime(at); if (bad) return toast(bad);
  model.setStart(id, at);
  toast("Clock changed.", "Undo", () => { if (model.clock(id)) model.putClock({ ...model.clock(id), start: c.start }); });
  closeTime();
}
function closeTime() { editingStart = false; $("meta").classList.remove("edit"); dialShape = ""; showDial(); }
$("meta").onchange = (e) => { if (e.target.matches("input")) { const at = readTime(); if (at && !badTime(at)) fillTime(at); } };
$("meta").onkeydown = (e) => {
  if (e.key === "Enter" && e.target.matches("input")) { e.preventDefault(); saveTime(); }
  if (e.key === "Escape") { e.stopPropagation(); closeTime(); }
};

// Clicking anywhere else saves the clock and closes its boxes. Nothing typed, nothing written.
document.addEventListener("pointerdown", (e) => {
  if (!editingStart || $("meta").contains(e.target)) return;
  if (`${field("start").value} ${field("worked").value}` === timeWas && Math.abs($("meta").dataset.at - (model.clock($("meta").dataset.job)?.start ?? 0)) < 60000) closeTime();
  else { saveTime(); if (editingStart) closeTime(); }
}, true);

let dockShape = "";
function showDock() {
  const shape = jobs.map((j) => { const c = model.clock(j.id); return [j.id, j.name, j.colorIndex, j.id === job?.id, !!c, !!c?.paused].join(); }).join("|");
  if (shape !== dockShape) {
    dockShape = shape; const had = document.activeElement?.closest?.("#dock [data-a]"), keep = had && [had.dataset.a, had.closest(".job").dataset.id];
    $("dock").innerHTML = jobs.map((j) => { const c = model.clock(j.id);
      return `<div class="job ${j.id === job?.id ? "sel" : ""} ${c ? "on" : ""}" data-id="${j.id}" style="--c:${css(colorOf(j))}">
        <button class="who" data-a="pick" aria-pressed="${j.id === job?.id}"><b>${esc(j.name)}</b><span></span></button>
        ${c ? `<button class="hold" data-a="pause">${c.paused ? "Resume" : "Pause"}</button>` : ""}
        <button class="go" data-a="${c ? "out" : "in"}" aria-label="${c ? "Clock out of" : "Clock in to"} ${esc(j.name)}">${c ? "Clock out" : "Clock in"}</button></div>`; }).join("");
    if (keep) $("dock").querySelector(`[data-id="${keep[1]}"] [data-a="${keep[0] === "in" ? "out" : keep[0] === "out" ? "in" : keep[0]}"]`)?.focus();
    layout();
  }
  for (const el of $("dock").children) {
    const j = model.job(el.dataset.id), c = model.clock(j.id); let t;
    if (c) { const s = model.workedSec(c); t = `${c.paused ? "Paused at " : ""}${Math.floor(s / 3600)}:${String(Math.floor(s / 60) % 60).padStart(2, "0")}${c.paused ? "" : ":" + String(s % 60).padStart(2, "0")}`; }
    else { const m = M.workedMinutes(model.day(j.id, dayKey(today))); t = m ? `${hm(m)} today` : `${cash(j.rate, j.currencyCode)} ${PER[j.payType]}`; }
    set(el.querySelector("span"), t);
  }
}
$("dock").onclick = (e) => {
  const b = e.target.closest("button"); if (!b) return;
  const id = b.closest(".job").dataset.id, j = model.job(id), a = b.dataset.a;
  if (a === "pick") { choose(id); goDay(0); }
  if (a === "in") clockIn(j); if (a === "pause") model.togglePause(id); if (a === "out") clockOut(j);
};
// The ring again, small, in the corner of the timesheet.
const mini = createDigits($("miniFig"), { weight: 8 }), miniSec = createDigits($("miniFig"), { weight: 8, small: 2 });
const [miniPlainSvg, miniSecSvg] = $("miniFig").children;
/** A piece of the day as an arc, noon at the top. */
function arc(a, b, r) {
  const at = (h) => { const t = (h - 12) * Math.PI / 12; return `${(80 + Math.sin(t) * r).toFixed(1)} ${(80 - Math.cos(t) * r).toFixed(1)}`; };
  return `M${at(a)}A${r} ${r} 0 ${b - a > 12 ? 1 : 0} 1 ${at(Math.min(b, a + 23.95))}`;
}
function showMini() {
  if (!job || view !== "book") return;
  const now = new Date(), key = dayKey(today), c = model.clock(job.id), done = [];
  for (const j of jobs) { const d = model.day(j.id, key), w = M.workedMinutes(d) / 60; if (!w) continue;
    const a = d.start ? hourOf(d.start) : 10; done.push({ a, b: Math.min(24, a + (d.start && d.end ? M.spanMinutes(d) / 60 : w)), job: j.id, color: colorOf(j) }); }
  const all = [...done, ...liveMarks(now).filter((t) => t.key === key).map((t) => ({ ...t, live: true }))];
  // Two employers at the same hour ride side by side.
  const arcs = all.map((t, i) => { const out = all.slice(0, i).some((o) => o.job !== t.job && o.a < t.b && t.a < o.b);
    const d = arc(t.a, Math.min(24, Math.max(t.b, t.a + .25)), out ? 75 : 66); return `<g class="${t.live ? "live" : ""}" style="--c:${css(t.color)}"><path d="${d}"/><path d="${d}"/></g>`; }).join("");
  const n = (hourOf(now) - 12) * Math.PI / 12;
  const html = `<circle class="rim" cx="80" cy="80" r="66"/>${[0, 12].map((h) => { const t = h * Math.PI / 12; return `<path class="tick" d="M${80 + Math.sin(t) * 61} ${80 - Math.cos(t) * 61}L${80 + Math.sin(t) * 57} ${80 - Math.cos(t) * 57}"/>`; }).join("")}${arcs}<circle class="now" cx="${(80 + Math.sin(n) * 66).toFixed(1)}" cy="${(80 - Math.cos(n) * 66).toFixed(1)}" r="5"/>`;
  const svg = $("ring").firstElementChild; if (svg.dataset.h !== html) { svg.innerHTML = html; svg.dataset.h = html; }
  const s = c ? model.workedSec(c) : 0, m = M.workedMinutes(model.day(job.id, key));
  const text = c ? `${Math.floor(s / 3600)}:${String(Math.floor(s / 60) % 60).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}` : hm(m);
  miniSecSvg.style.display = c ? "" : "none"; miniPlainSvg.style.display = c ? "none" : ""; (c ? miniSec : mini).set(text);
  $("mini").classList.toggle("on", !!c); $("mini").classList.toggle("paused", !!c?.paused); $("mini").style.setProperty("--c", css(colorOf(job)));
  set($("miniNote"), !c ? "today" : c.paused ? "Paused" : job.payType === "hourly" ? cash(model.livePay(job, c), job.currencyCode) : "On the clock");
  set($("miniText"), `${job.name}, ${c ? text.slice(0, -3) : text}. Open the clock`);
  set($("miniGo"), c ? "Clock out" : "Clock in"); $("miniHold").hidden = !c; set($("miniHold"), c?.paused ? "Resume" : "Pause");
}
$("ring").onclick = () => { closeBook(); goDay(0); };
$("miniGo").onclick = () => (model.clock(job.id) ? clockOut(job) : clockIn(job));
$("miniHold").onclick = () => model.togglePause(job.id);
const buzz = (p) => { if (navigator.userActivation?.hasBeenActive) navigator.vibrate?.(p); };
function clockIn(j) { choose(j.id); goDay(0); model.clockIn(j.id); shock(colorOf(j)); buzz(18); }
function clockOut(j, monday = false) {
  const live = liveMarks(new Date()).filter((t) => t.job === j.id).at(-1);
  const done = monday ? model.clockOutToMonday(j.id) : model.clockOut(j.id); if (!done) return;
  choose(j.id);
  if (live && view === "now") { S.burst = calm.matches ? 9 : 0; S.burstAt = live; }
  shock([1, 1, 1], .8); buzz([14, 40, 24]);
  if (done.text) return toast(done.text, done.undo ? "Undo" : "", done.undo);
  toast(done.worked ? `${hm(done.worked)} saved for ${j.name}.` : `Under a minute, so no hours were added for ${j.name}.`, "Undo", done.undo);
}
function toMonday(d) {
  if (!M.isWorked(d)) {
    const name = d.date.toLocaleDateString("en-US", { weekday: "short", month: "short", day: "numeric" }), mine = model.job(d.jobID).name, c = model.clock(d.jobID);
    if (c && dayKey(c.start) === d.key) return toast(`${mine} is still on the clock. Clock out first, or press Clock out onto Monday on the Clock page.`);
    const other = model.jobs().find((j) => j.id !== d.jobID && M.isWorked(model.day(j.id, d.key)));
    return toast(other ? `${mine} has no hours on ${name}. That day's ${hm(M.workedMinutes(model.day(other.id, d.key)))} is under ${other.name}.` : `${mine} has no hours on ${name} yet.`,
      other ? `Move it to ${mine}, Monday` : "", other && (() => { const r = model.countOnMonday(d.jobID, d.key, other.id); if (r) toast(r.text, r.undo ? "Undo" : "", r.undo); }));
  }
  const r = model.countOnMonday(d.jobID, d.key); if (r) toast(r.text, r.undo ? "Undo" : "", r.undo);
}
function choose(id) { if (job?.id === id) return; chosen = id; store.set("job", id); at = null; dialShape = ""; changed(); }

const count = { v: 0, to: null, job: null };
/** The employer the dial is about: on a past day, whoever that day was for. */
const chosenJob = () => (focusDay() ? dialJob(dayKey(dateOf(focusDay()))) : job);
function showTally() {
  if (!chosenJob()) return;
  const job = chosenJob();
  const p = model.period(job, dateOf(focusDay())), s = model.summary(job, p);
  set($("tallyLabel"), job.cycle === "contract" ? "This contract so far" : p.end >= today ? "This period so far" : `${fMon(p.start)} to ${fMon(p.end)}`);
  if (count.to !== s.liveTotal || count.job !== job.id) {
    const from = count.job === job.id ? count.v : 0, to = s.liveTotal; count.to = to; count.job = job.id;
    if (Math.abs(to - from) < .5) { count.v = to; set($("tallySum"), cash(to, job.currencyCode)); }
    else tween(900, (k) => { if (count.to !== to) return; count.v = from + (to - from) * easeOut(k); set($("tallySum"), cash(count.v, job.currencyCode)); });
  }
  const days = s.daysWorked + (s.liveMinutes > s.workedMinutes && !M.isWorked(model.day(job.id, dayKey(model.clock(job.id).start))) ? 1 : 0);
  set($("tallySub"), `${hm(s.liveMinutes)} over ${days} day${days === 1 ? "" : "s"}${job.cycle === "contract" || p.end < today ? "" : `, ends ${fMon(p.end)}`}`);
}
$("tallyOpen").onclick = () => { choose(chosenJob().id); openBook(); };

/** A mouse wheel that clicks round, not a trackpad: a click is a whole day. Chrome and Safari on a Mac
    report a click as a multiple of 4.0002 pixels, Windows as 120 wheel units, Firefox in lines. */
function notched(e, d) {
  if (e.deltaMode) return true; if (e.deltaX && e.deltaY) return false;
  const t = Math.abs(d) / 4.000244140625; if (d % 1 && t > .9 && Math.abs(t - Math.round(t)) < .001) return true;
  return Math.abs(d) >= 100 && !!e.wheelDelta && e.wheelDelta % 120 === 0;
}
function goDay(n) { fly.to = Math.max(fly.min, Math.min(0, n)); fly.snapAt = 0; lastInput = performance.now(); if (calm.matches) { S.focus = fly.to; dirty = true; showDial(); showTally(); } }
{
  const el = $("now"), free = (e) => !e.target.closest("button, input, .dock, .tally, .meta.edit");
  el.addEventListener("wheel", (e) => {
    e.preventDefault(); if (editingStart) return; lastInput = performance.now();
    const d = Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY; if (!d) return;
    if (notched(e, d)) return goDay(Math.round(fly.to) - Math.sign(d) * Math.min(3, Math.max(1, Math.trunc(Math.abs(d) / (e.deltaMode ? 4 : 160)))));
    fly.to = Math.max(fly.min - .3, Math.min(.25, fly.to - d * (e.deltaMode ? .33 : .011))); fly.snapAt = performance.now() + 140;
  }, { passive: false });
  el.addEventListener("pointerdown", (e) => { if (!free(e) || e.button) return; el.setPointerCapture(e.pointerId); fly.down = { x: e.clientX, y: e.clientY, from: fly.to, far: 0, big: !!e.target.closest("#big"), t: performance.now(), v: 0 }; });
  el.addEventListener("pointermove", (e) => {
    lastInput = performance.now();
    if (e.pointerType === "mouse") { fly.mx = e.clientX / innerWidth * 2 - 1; fly.my = -(e.clientY / innerHeight * 2 - 1); }
    const d = fly.down;
    if (d) {
      const dx = e.clientX - d.x, dy = e.clientY - d.y, pull = (-dx * S.sweep[0] + dy * Math.max(S.sweep[1], .4)) / 58; d.far = Math.max(d.far, Math.hypot(dx, dy));
      if (d.far > 5) { el.classList.add("drag"); $("tip").hidden = true; const to = Math.max(fly.min - .4, Math.min(.4, d.from - pull)), t = performance.now(); d.v = .7 * d.v + .3 * (to - fly.to) / Math.max(.004, (t - d.t) / 1000); d.t = t; fly.to = to; }
    } else hover(e);
  });
  const up = (e) => {
    const d = fly.down; if (!d) return; fly.down = null; el.classList.remove("drag");
    if (d.far <= 5 && e.type === "pointerup" && d.big && focusDay() === 0) return clickTime();
    if (d.far <= 5 && e.type === "pointerup") { const h = nearest(e.clientX, e.clientY, e.pointerType === "touch" ? 34 : 24); if (h) { if (h.n === focusDay()) { choose(h.job); openBook(h.key); } else goDay(h.n); } return; }
    const throwBy = performance.now() - d.t < 60 ? d.v * .28 : 0;
    goDay(Math.round(fly.to + throwBy));
  };
  el.addEventListener("pointerup", up); el.addEventListener("pointercancel", up);
  el.addEventListener("pointerleave", () => { $("tip").hidden = true; S.hover = 1e6; fly.mx = fly.my = 0; });
}
function nearest(x, y, reach) {
  if (!scene || S.morph) return null;
  const inDial = Math.hypot(x - S.dial.x, y - S.dial.y) < S.dial.r * .8; let best = null, bd = reach;
  for (const t of dayMarks) {
    if (inDial && t.n !== focusDay()) continue;
    for (const f of [.15, .5, .85]) { const q = scene.locate(t.n, t.a + (Math.min(t.b - t.a, t.worked)) * f, t.lane); if (!q || q.s > 24) continue;
      const d = Math.hypot(q.x - x, q.y - y); if (d < bd) { bd = d; best = { ...t, x: q.x, y: q.y }; } }
  }
  return best;
}
function hover(e) {
  const h = e.target.closest?.("button, .dock, .tally") ? null : nearest(e.clientX, e.clientY, 24), tip = $("tip");
  $("now").classList.toggle("hit", !!h); S.hover = h ? h.n : 1e6; tip.hidden = !h; if (!h) return;
  const j = model.job(h.job), d = model.day(h.job, h.key);
  set(tip, `${fDay(d.date)}: ${hm(M.workedMinutes(d))}, ${cash(M.dayTotal(d, j), j.currencyCode)}${jobs.length > 1 ? `, ${j.name}` : ""}`);
  const w = tip.offsetWidth; tip.style.transform = `translate(${Math.max(8, Math.min(innerWidth - w - 8, h.x - w / 2))}px, ${Math.max(8, h.y - 58)}px)`;
}

// ---------------------------------------------------------------------------
// The timesheet

let period = null, rowEls = new Map(), rowsShape = "", trackBoxes = new Map();
const rowOf = (t) => (t.job === job?.id && trackBoxes.get(t.key)) || null;

function openBook(key) {
  if (key) at = fromKey(key);
  else if (view !== "book") at = job.cycle === "contract" ? null : dateOf(focusDay());
  if (view === "book") { showBook(); return; }
  view = "book"; document.body.dataset.view = view; nav();
  $("book").hidden = false; $("book").classList.add("unrolling"); $("book").classList.remove("landed"); scrollTo(0, 0);
  rowsShape = ""; showBook(); if (key) rowEls.get(key)?.scrollIntoView({ block: "nearest" });
  measureRows(); $("tip").hidden = true;
  $("now").inert = true; $("now").style.transition = "opacity .3s"; $("now").style.opacity = 0;
  const from = S.morph; tweens = tweens.filter((t) => t.kind !== "morph");
  setTimeout(() => $("book").classList.remove("unrolling"), calm.matches ? 0 : 420);
  const t = tween(1250, (k) => { S.morph = from + (1 - from) * ease(k); dirty = true; }, () => {
    $("now").hidden = true; $("book").classList.add("landed"); landedView = true; dirty = true;
    if (key) { const r = rowEls.get(key); if (phone.matches) r?.classList.add("open"); r?.querySelector(".h input")?.focus({ preventScroll: true }); }
  }); if (t) t.kind = "morph";
}
function closeBook() {
  if (view === "now") return;
  commitFocused();
  const p = period, n = p && p.end < today ? indexOf(p.end) : 0;
  view = "now"; document.body.dataset.view = view; nav();
  measureRows(); landedView = false; $("book").classList.remove("landed"); $("book").classList.add("unrolling");
  $("now").hidden = false; $("now").inert = false; layout(); fly.to = S.focus = Math.max(fly.min, Math.min(0, n)); dialShape = ""; showDial(); showTally();
  const from = S.morph; tweens = tweens.filter((t) => t.kind !== "morph");
  const t = tween(1000, (k) => { S.morph = from * (1 - ease(k)); $("now").style.opacity = Math.max(0, k * 2 - 1); dirty = true; }, () => { $("book").hidden = true; trackBoxes.clear(); remark(); $("now").style.opacity = ""; $("now").style.transition = ""; });
  if (t) t.kind = "morph";
}
const nav = () => { $("goNow").setAttribute("aria-pressed", view === "now"); $("goBook").setAttribute("aria-pressed", view === "book"); };
$("goNow").onclick = closeBook; $("goBook").onclick = () => openBook();

/** Where each row's strip of day is on the page, so the coil can land on it. */
function measureRows() {
  trackBoxes = new Map(); let i = 0;
  for (const [key, el] of rowEls) {
    const r = el.querySelector(".track").getBoundingClientRect(); if (!r.width) continue;
    S.flat = [r.left, r.right]; trackBoxes.set(key, { y: r.top + (phone.matches ? 13 : 19), h: phone.matches ? 12 : 14, i: Math.min(i++, 13) });
  }
  remark();
}
function remark() { dayMarks = marks().map((t) => ({ ...t, row: rowOf(t) })); dirty = true; }

function showBook() {
  if (!job) return;
  period = model.period(job, at ?? new Date());
  const all = model.jobs();
  const tabs = all.map((j) => `<button data-id="${j.id}" aria-pressed="${j.id === job.id}" style="--c:${css(colorOf(j))}"><i></i>${esc(j.name)}</button>`).join("");
  if ($("tabs").dataset.h !== tabs) { $("tabs").innerHTML = tabs; $("tabs").dataset.h = tabs; }
  const contract = job.cycle === "contract";
  set($("range"), contract ? `All of ${job.name}` : `${fMon(period.start)} to ${fMon(period.end)}${period.end.getFullYear() !== today.getFullYear() ? `, ${period.end.getFullYear()}` : ""}`);
  $("prev").hidden = $("next").hidden = contract; $("next").disabled = period.end >= today && !model.days(job.id).some((d) => d.date > period.end); $("current").hidden = contract || (period.start <= today && period.end >= today);
  $("addDay").hidden = !contract; $("addDate").max = dayKey(today);

  const days = model.grid(job, period), shape = [job.id, dayKey(period.start), job.extras.map((e) => e.id + e.name), days.map((d) => d.key)].join();
  if (shape !== rowsShape) {
    commitFocused(); rowsShape = shape; rowEls = new Map();
    const head = document.createElement("div"); head.className = "row head";
    head.innerHTML = `<span>Day</span><div class="scale"><span style="left:0">12 am</span><span style="left:25%">6 am</span><span style="left:50%">noon</span><span style="left:75%">6 pm</span><span style="left:100%">12 am</span></div><span>In</span><span>Out</span><span>Hours</span><span>Extras</span><span class="n">Note</span><span style="text-align:right">Total</span><span></span>`;
    $("rows").replaceChildren(head, ...days.map(buildRow));
    if (landedView) measureRows();
  }
  for (const d of days) fillRow(d);
  showTotals(); showMini();
  const st = model.stamp(job, period), sent = !!st.sentAt;
  $("sent").classList.toggle("yes", sent); set($("sent"), sent ? `Sent ${fMon(new Date(st.sentAt))}` : "Mark as sent"); $("sent").setAttribute("aria-pressed", sent);
}
function showTotals() {
  const s = model.summary(job, period);
  set($("due"), cash(s.liveTotal, job.currencyCode));
  set($("dueSub"), [`${hm(s.liveMinutes)} hours`, ...s.extras.map((e) => `${e.name} ${cash(e.amount, job.currencyCode)}`)].join(" + "));
}

function buildRow(d) {
  const el = document.createElement("div"), day = d.date.getDay();
  el.className = `row${+d.date === +today ? " today" : ""}${day % 6 === 0 ? " rest" : ""}`; el.dataset.key = d.key; el.style.setProperty("--c", css(colorOf(job)));
  const name = fDay(d.date);
  el.innerHTML = `<button class="d" tabindex="${phone.matches ? 0 : -1}"></button><div class="track"></div>
    <input class="in" type="time" aria-label="In, ${name}"><input class="out" type="time" aria-label="Out, ${name}">
    <div class="h"><input inputmode="text" placeholder="0:00" aria-label="Hours, ${name}" autocomplete="off"></div>
    <div class="x"></div><div class="n"><input placeholder="Note" aria-label="Note, ${name}" autocomplete="off">${day % 6 ? "" : `<button class="line mon" title="Count this day's work on Monday instead" aria-label="Count ${name} on Monday">→ Mon</button>`}</div>
    <div class="t"></div><button class="wipe" aria-label="Clear ${name}" title="Clear this day">×</button>`;
  rowEls.set(d.key, el); return el;
}
const val = (input, v) => { if (document.activeElement !== input && input.value !== v) input.value = v; };
const hhmm = (d) => (d ? `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}` : "");
function fillRow(d) {
  const el = rowEls.get(d.key); if (!el) return;
  const q = (s) => el.querySelector(s), has = M.hasAnyData(d), w = M.workedMinutes(d);
  const others = jobs.filter((j) => j.id !== job.id && M.isWorked(model.day(j.id, d.key)));
  const name = esc(fDay(d.date)) + others.map((j) => `<i style="--c:${css(colorOf(j))}" title="Also ${esc(j.name)}"></i>`).join("");
  if (q(".d").dataset.h !== name) { q(".d").innerHTML = name; q(".d").dataset.h = name; }
  val(q(".in"), hhmm(d.start)); val(q(".out"), hhmm(d.end)); val(q(".h input"), w || d.workedMinutesOverride != null ? hm(w) : ""); val(q(".n input"), d.note ?? "");
  q(".h input").classList.toggle("set", M.overrideDiffersFromSpan(d)); q(".h input").title = M.overrideDiffersFromSpan(d) ? `Set by hand. The times span ${hm(M.spanMinutes(d))}. Clear it to follow the times.` : "";
  set(q(".t"), has ? cash(M.dayTotal(d, job), job.currencyCode) : "–"); q(".t").classList.toggle("no", !has); q(".wipe").style.visibility = has ? "" : "hidden"; q(".mon")?.classList.toggle("none", !M.isWorked(d));
  drawTrack(el, d);
  const defs = [...job.extras.map((e) => ({ id: e.id, name: e.name, amount: Number(e.defaultAmount) }))];
  for (const e of d.extras) if (!defs.some((x) => x.id === e.definitionID)) defs.push({ id: e.definitionID, name: e.name, amount: Number(e.amount) });
  const html = defs.map((x) => { const on = d.extras.find((e) => e.definitionID === x.id);
    return `<span class="${on ? "on" : ""}" data-id="${esc(x.id)}"><button aria-pressed="${!!on}">${esc(x.name)}${on ? "" : ` ${cash(x.amount, job.currencyCode)}`}</button>${on ? `<input inputmode="decimal" aria-label="${esc(x.name)} amount" value="${Number(on.amount).toFixed(2)}">` : ""}</span>`; }).join("");
  if (q(".x").dataset.h !== html && !q(".x").contains(document.activeElement?.closest?.("input"))) { const f = q(".x").contains(document.activeElement) && document.activeElement.closest("span")?.dataset.id; q(".x").innerHTML = html; q(".x").dataset.h = html; if (f) q(`.x [data-id="${CSS.escape(f)}"] button`)?.focus(); }
}
function drawTrack(el, d) {
  const c = model.clock(job.id), now = new Date(), parts = [], pc = (h) => `${(h / 24 * 100).toFixed(3)}%`, w = M.workedMinutes(d) / 60;
  let a = null, b = null;
  if (w || (d.start && d.end)) {
    a = d.start ? hourOf(d.start) : 10; b = Math.min(24, a + (d.start && d.end ? M.spanMinutes(d) / 60 : w)); const solid = Math.min(b, a + w);
    if (b - solid > .05) parts.push(`<div class="bar thin" style="left:${pc(a)};width:${pc(b - a)}"></div>`);
    if (w) parts.push(`<div class="bar" style="left:${pc(a)};width:${pc(solid - a)}"></div>`);
  }
  if (c) for (const t of liveMarks(now)) if (t.job === job.id && t.key === d.key) parts.push(`<div class="bar live" style="left:${pc(t.a)};width:${pc(t.b - t.a)}"></div>`);
  if (d.start && d.end) parts.push(`<div class="grip" data-g="start" style="left:${pc(a)}"></div><div class="grip" data-g="end" style="left:${pc(b)}"></div>`);
  const tr = el.querySelector(".track"), html = parts.join(""); if (tr.dataset.h !== html && !tr.dataset.busy) { tr.innerHTML = html; tr.dataset.h = html; }
}
function showLiveRow() {
  const c = model.clock(job.id); if (!c) return;
  for (const k of new Set([dayKey(c.start), dayKey(new Date())])) { const el = rowEls.get(k); if (el) drawTrack(el, model.day(job.id, k)); }
  showTotals();
}

const dayOf = (el) => model.day(job.id, el.closest(".row").dataset.key);
/** A typed time on that day. An end before the start means the next morning. */
function withTime(d, which, text) {
  if (!text) return { ...d, [which]: null };
  const [h, m] = text.split(":").map(Number), t = (n = 0) => new Date(d.date.getFullYear(), d.date.getMonth(), d.date.getDate() + n, h, m);
  const next = { ...d, [which]: t() };
  if (next.start && next.end) { const e = next.end; let end = new Date(d.date.getFullYear(), d.date.getMonth(), d.date.getDate(), e.getHours(), e.getMinutes()); if (end <= next.start) end = M.addDays(end, 1).setHours(e.getHours(), e.getMinutes()); next.end = new Date(end); }
  return next;
}
function commit(input) {
  const row = input.closest(".row"); if (!row || !job) return; const d = dayOf(input); let next = null;
  if (input.matches(".in, .out")) { const k = input.matches(".in") ? "start" : "end"; if (input.value !== hhmm(d[k])) next = withTime(d, k, input.value); }
  else if (input.closest(".n")) { if (input.value.trim() !== (d.note ?? "")) next = { ...d, note: input.value.trim() }; }
  else if (input.closest(".h")) {
    const t = input.value.trim(), min = parseDuration(t), was = M.workedMinutes(d);
    if (!t) { if (d.workedMinutesOverride != null) next = model.withHours(d, null); else input.value = was ? hm(was) : ""; }
    else if (min == null || min > 1440) { toast(min == null ? "Type hours like 3, 3.5 or 3:30." : "A day only has 24 hours."); input.value = was ? hm(was) : ""; }
    else if (min !== was) next = model.withHours(d, min); else input.value = hm(was);
  } else if (input.closest(".x")) {
    const id = input.closest("span").dataset.id, v = parseFloat(input.value.replace(/[$,\s]/g, "")); const e = d.extras.find((x) => x.definitionID === id);
    if (e && isFinite(v) && v >= 0 && v !== Number(e.amount)) next = { ...d, extras: d.extras.map((x) => (x === e ? { ...x, amount: M.round2(v) } : x)) }; else if (e) input.value = Number(e.amount).toFixed(2);
  }
  // A day that starts here gets the extras marked "every day".
  if (next && !M.hasAnyData(d) && M.isWorked(next)) next.extras = model.defaults(job);
  if (next) { model.setDay(next); if (document.activeElement === input && input.closest(".h")) input.value = hm(M.workedMinutes(next)); }
}
function commitFocused() { const a = document.activeElement; if (a?.matches?.("#rows input")) commit(a); }
$("rows").addEventListener("change", (e) => commit(e.target));
$("rows").addEventListener("focusin", (e) => { if (e.target.matches(".h input")) e.target.select(); });
$("rows").addEventListener("focusout", (e) => { if (e.target.matches("input")) setTimeout(() => { if (view === "book" && e.target.isConnected) fillRow(dayOf(e.target)); }); });
$("rows").addEventListener("keydown", (e) => {
  if (!e.target.matches("input")) return;
  if (e.key === "Enter") { e.preventDefault(); commit(e.target); e.target.blur(); }
  if (e.key === "Escape") { const d = dayOf(e.target), i = e.target; i.value = i.matches(".in") ? hhmm(d.start) : i.matches(".out") ? hhmm(d.end) : i.closest(".n") ? d.note : i.closest(".h") ? (M.workedMinutes(d) ? hm(M.workedMinutes(d)) : "") : i.defaultValue; i.blur(); e.stopPropagation(); }
});
$("rows").addEventListener("click", (e) => {
  const row = e.target.closest(".row"); if (!row?.dataset.key) return; const d = dayOf(row);
  if (e.target.closest(".mon")) toMonday(d);
  else if (e.target.closest(".wipe")) { model.clearDay(job.id, d.key); toast(`${fDay(d.date)} cleared.`, "Undo", () => model.setDay(d)); }
  else if (e.target.closest(".x button")) { const id = e.target.closest("span").dataset.id, def = job.extras.find((x) => x.id === id), on = d.extras.some((x) => x.definitionID === id);
    model.setDay({ ...d, extras: on ? d.extras.filter((x) => x.definitionID !== id) : [...d.extras, { id: newId(), definitionID: id, name: def.name, amount: Number(def.defaultAmount) }] }); }
  else if (phone.matches && (e.target.closest(".d, .t") || e.target === row)) row.classList.toggle("open");
});

// Draw a shift on the strip, or pull either end of one. Snaps to quarter hours.
$("rows").addEventListener("pointerdown", (e) => {
  const tr = e.target.closest(".track"); if (!tr || e.button) return;
  const g = e.target.closest(".grip")?.dataset.g; if (e.pointerType === "touch" && !g) return;
  const d = dayOf(tr); if (!g && (d.start || d.end || d.workedMinutesOverride != null)) return;
  e.preventDefault(); commitFocused(); document.activeElement?.blur?.();
  const box = tr.getBoundingClientRect(), at_ = (x) => Math.round(Math.max(0, Math.min(1, (x - box.left) / box.width)) * 96) * 15, mk = (min) => new Date(d.date.getFullYear(), d.date.getMonth(), d.date.getDate(), 0, min);
  const first = at_(e.clientX); let next = null; tr.dataset.busy = 1; tr.setPointerCapture(e.pointerId);
  const move = (ev) => {
    let m = at_(ev.clientX), a, b;
    if (g) { a = hourOf(d.start) * 60; b = a + M.spanMinutes(d); if (g === "start") a = Math.min(m, b - 15); else b = Math.max(m, a + 15); } else { a = Math.min(first, m); b = Math.max(first, m); }
    if (b - a < 15) return; next = { ...d, start: mk(a), end: mk(b) };
    const el = tr.closest(".row"); delete tr.dataset.busy; drawTrack(el, next); tr.dataset.busy = 1;
    el.querySelector(".in").value = hhmm(next.start); el.querySelector(".out").value = hhmm(next.end); el.querySelector(".h input").value = hm(M.workedMinutes(next)); set(el.querySelector(".t"), cash(M.dayTotal(next, job), job.currencyCode));
  };
  const end = (ev) => { tr.removeEventListener("pointermove", move); tr.removeEventListener("pointerup", end); tr.removeEventListener("pointercancel", end); delete tr.dataset.busy;
    if (next && ev.type === "pointerup") { if (!g) next.extras = model.defaults(job); model.setDay(next); } else fillRow(d); };
  tr.addEventListener("pointermove", move); tr.addEventListener("pointerup", end); tr.addEventListener("pointercancel", end);
});

$("tabs").onclick = (e) => { const b = e.target.closest("button"); if (b) { commitFocused(); choose(b.dataset.id); } };
const step = (n) => { commitFocused(); at = M.addDays(period.start, n * M.PERIOD_LENGTH); showBook(); showTally(); };
$("prev").onclick = () => step(-1); $("next").onclick = () => step(1); $("current").onclick = () => { commitFocused(); at = null; showBook(); };
$("sent").onclick = () => model.setStamp(job, period, { sentAt: model.stamp(job, period).sentAt ? null : new Date().toISOString() });
$("addDay").onsubmit = (e) => { e.preventDefault(); const key = $("addDate").value; if (!key) return;
  // A day with nothing in it has no row in a contract, so it starts with one hour to edit.
  if (!M.hasAnyData(model.day(job.id, key))) model.setDay(model.withHours({ ...model.day(job.id, key), extras: model.defaults(job) }, 60));
  $("addDate").value = ""; showBook(); const r = rowEls.get(key); r?.classList.add("open"); r?.scrollIntoView({ block: "center" }); r?.querySelector(".h input")?.focus(); };

const long = (d) => d.toLocaleDateString("en-CA", { month: "short", day: "numeric", year: "numeric" });
const download = (name, blob) => { const url = URL.createObjectURL(blob), a = Object.assign(document.createElement("a"), { href: url, download: name }); document.body.append(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(url), 2000); };
const paper = () => ({ ...job, yourName: model.person().yourName });
X.configure({ settings: paper, recordedDays: (p) => model.recorded(job, p), summaryFor: (p) => M.summarise(model.recorded(job, p), job), isoDay: dayKey, monthDayYear: long,
  clockTime: (d) => hhmm(d) || "—", hours2: (m) => (m / 60).toFixed(2), plain: (v) => Number(v).toFixed(2), round2: M.round2, spanMinutes: M.spanMinutes, workedMinutes: M.workedMinutes,
  overrideDiffersFromSpan: M.overrideDiffersFromSpan, basePay: M.basePay, dayTotal: M.dayTotal, download });
$("exports").onclick = async (e) => {
  const x = e.target.closest("button")?.dataset.x; if (!x) return; $("exports").hidePopover(); commitFocused();
  if (!model.recorded(job, period).length) { toast("There are no hours in this period yet."); return; }
  try {
    if (x === "png") await downloadPNG(period, { settings: paper(), summary: M.summarise(model.recorded(job, period), job), monthDayYear: long, isoDay: dayKey, plain: (v) => Number(v).toFixed(2), hours2: (m) => (m / 60).toFixed(2), download });
    if (x === "xlsx") X.downloadXLSX(period); if (x === "csv") X.downloadCSV(period); if (x === "print") X.printSheet(period);
  } catch (err) { console.error(err); toast("That export did not work. Try another format."); return; }
  const was = model.stamp(job, period), now = new Date().toISOString(), j = job, p = period;
  model.setStamp(j, p, { lastExportedAt: now });
  if (!was.sentAt) toast("Exported.", "Mark as sent", () => model.setStamp(j, p, { sentAt: now }));
};

// ---------------------------------------------------------------------------
// Settings

/** Each device keeps its own look: a phone in a dark room and a desk by a window want different ones. */
function wear(id) {
  look = LOOKS[id] ?? LOOKS.sky; COLORS = look.jobs; S.look = look.scene; store.set("look", id);
  document.documentElement.dataset.look = id; document.querySelector("meta[name=theme-color]").content = look.bar;
  dockShape = rowsShape = ""; changed(); layout(); shock(look.jobs[0], .8);
}
document.querySelector("meta[name=theme-color]").content = look.bar;
let editing = null;
function openSettings() { editing = job?.id; drawSettings(); $("settings").showModal(); }
$("goSettings").onclick = openSettings;
let admin = null;
async function showAdmin() { admin ??= (await import("./admin.js")).createAdmin({ api, box: $("admin"), esc, toast }); admin.open(); }
$("goAdmin").onclick = showAdmin;
/** Whether to offer the button. The database decides what it can do. */
async function askRole() {
  let role = null; try { role = await api.rpc("my_role"); } catch { /* offline, or the database update is still to come */ }
  const on = role === "owner" || role === "admin"; $("goAdmin").hidden = !on;
  if (on && location.hash === "#admin") showAdmin();
}
function drawSettings() {
  const all = model.jobs({ archived: true }), j = all.find((x) => x.id === editing) ?? all[0], top = $("settings").scrollTop; editing = j?.id;
  const opt = (list, v) => list.map(([k, t]) => `<option value="${k}" ${k === v ? "selected" : ""}>${t}</option>`).join("");
  $("settings").innerHTML = `<header><h2>Settings</h2><button class="solid" data-a="close">Done</button></header>
    <div class="tabs">${all.map((x) => `<button data-a="job" data-id="${x.id}" aria-pressed="${x.id === editing}" style="--c:${css(colorOf(x))}"><i></i>${esc(x.name)}${x.archived ? " (archived)" : ""}</button>`).join("")}<button data-a="add">+ Employer</button></div>
    ${j ? `<h3>Pay from ${esc(j.name)}</h3><div class="two">
      <label class="wide">Employer<input data-f="name" value="${esc(j.name)}"></label>
      <label>Paid<select data-f="payType">${opt([["hourly", "By the hour"], ["daily", "By the day"], ["monthly", "By the month"]], j.payType)}</select></label>
      <label>Rate ${PER[j.payType]}<input data-f="rate" inputmode="decimal" value="${Number(j.rate).toFixed(2)}"></label>
      <label>Currency<select data-f="currencyCode">${opt([...new Set(["CAD", "USD", "EUR", "GBP", j.currencyCode])].map((c) => [c, c]), j.currencyCode)}</select></label>
      <label>Billing<select data-f="cycle">${opt([["fortnight", "Every two weeks"], ["contract", "One total, no periods"]], j.cycle)}</select></label>
      ${j.cycle === "contract" ? "" : `<label>A period starts on<input type="date" data-f="periodAnchor" value="${j.periodAnchor}"></label>`}
      <label class="${j.cycle === "contract" ? "wide" : ""}">Their email<input type="email" data-f="bossEmail" value="${esc(j.bossEmail)}"></label>
      <div class="wide swatches" role="group" aria-label="Colour">${COLORS.map((c, i) => `<button data-a="color" data-i="${i}" aria-label="Colour ${i + 1}" aria-pressed="${((j.colorIndex % 6) + 6) % 6 === i}" style="--c:${css(c)}"><i></i></button>`).join("")}</div></div>
      <h3>Extras you can add to a day</h3>
      ${j.extras.map((x) => `<div class="extra" data-id="${esc(x.id)}"><input data-e="name" aria-label="Name" value="${esc(x.name)}"><input data-e="defaultAmount" inputmode="decimal" aria-label="Usual amount" value="${Number(x.defaultAmount).toFixed(2)}"><label><input type="checkbox" data-e="onByDefault" ${x.onByDefault ? "checked" : ""}>Every day</label><button class="wipe" data-a="unextra" aria-label="Remove ${esc(x.name)}" style="visibility:visible">×</button></div>`).join("")}
      <button class="line" data-a="extra">Add an extra</button>
      <div class="acts2"><button class="line" data-a="archive">${j.archived ? "Bring back" : "Archive"} ${esc(j.name)}</button>${model.canDelete(j.id) ? `<button class="line" data-a="delete">Delete ${esc(j.name)}</button>` : ""}</div>` : ""}
    <h3>Look on this device</h3><div class="looks" role="group" aria-label="Look">${Object.entries(LOOKS).map(([id, l]) => `<button data-a="look" data-id="${id}" aria-pressed="${l === look}">${picture(l)}<span>${l.name}</span></button>`).join("")}</div>
    <h3>You</h3><label>Name on the timesheet<input data-p="yourName" value="${esc(model.person().yourName)}" autocomplete="name"></label>
    <h3>Account</h3><p>${esc(api.user?.email ?? "")}</p>
    <form id="pw" class="acts2" style="align-items:end"><label style="flex:1">New password<input type="password" autocomplete="new-password" minlength="8" required></label><button class="line">Change</button></form>
    <div class="acts2"><button class="line" data-a="out">Sign out</button></div>
    <h3>Keys</h3><p>Left and right fly through the days. T is today, C clocks in or out, P pauses, S opens the timesheet.</p>`;
  $("settings").scrollTop = top;
}
$("settings").addEventListener("change", (e) => {
  const el = e.target, j = model.job(editing); if (!j && !el.dataset.p) return;
  const num = (v) => { const n = parseFloat(String(v).replace(/[$,\s]/g, "")); return isFinite(n) && n >= 0 ? n : null; };
  if (el.dataset.p) model.setPerson({ [el.dataset.p]: el.value.trim() });
  else if (el.dataset.f) { let v = el.value.trim(); const f = el.dataset.f;
    if (f === "rate") { v = num(v); if (v == null) { toast("Type the rate as a number."); drawSettings(); return; } v = Math.round(v * 1e4) / 1e4; }
    if ((f === "name" || f === "periodAnchor") && !v) { drawSettings(); return; } model.setJob(j.id, { [f]: v }); }
  else if (el.dataset.e) { const id = el.closest(".extra").dataset.id, f = el.dataset.e; let v = el.type === "checkbox" ? el.checked : el.value.trim(); if (f === "defaultAmount") v = num(v) ?? 0; if (f === "name" && !v) { drawSettings(); return; }
    model.setJob(j.id, { extras: j.extras.map((x) => (x.id === id ? { ...x, [f]: v } : x)) }); }
  else return;
  // Redraw after the focus has moved on, so tabbing through fields is not interrupted.
  setTimeout(() => { if (!$("settings").querySelector("input:focus, select:focus")) drawSettings(); });
});
$("settings").addEventListener("click", async (e) => {
  if (e.target === $("settings")) return $("settings").close();
  const b = e.target.closest("[data-a]"); if (!b) return; const a = b.dataset.a, j = model.job(editing);
  if (a === "close") return $("settings").close();
  if (a === "look") { wear(b.dataset.id); drawSettings(); $("settings").querySelector(`[data-a=look][data-id=${b.dataset.id}]`).focus({ preventScroll: true }); return; }
  if (a === "job") editing = b.dataset.id;
  if (a === "add") editing = model.addJob("New employer");
  if (a === "color") model.setJob(j.id, { colorIndex: +b.dataset.i });
  if (a === "extra") model.setJob(j.id, { extras: [...j.extras, { id: newId(), name: "New extra", defaultAmount: 10, onByDefault: false }] });
  if (a === "unextra") model.setJob(j.id, { extras: j.extras.filter((x) => x.id !== b.closest(".extra").dataset.id) });
  if (a === "archive") { if (!j.archived && jobs.length < 2) return toast("Keep at least one employer active."); if (model.clock(j.id)) return toast("Clock out first."); model.setJob(j.id, { archived: !j.archived }); }
  if (a === "delete") { model.deleteJob(j.id); editing = null; }
  if (a === "out") { $("settings").close(); return signOut(); }
  drawSettings(); if (a === "add") { const i = $("settings").querySelector("[data-f=name]"); i.focus(); i.select(); }
});
$("settings").addEventListener("submit", async (e) => { e.preventDefault(); const i = e.target.querySelector("input"); try { await api.setPassword(i.value); i.value = ""; toast("Password changed."); } catch (err) { toast(err instanceof Unreachable ? "You're offline. Try again in a moment." : "That password was not accepted."); } });

// ---------------------------------------------------------------------------
// Sync state, sign in, keys

function showStatus(s) {
  const n = s.waiting, held = n ? `, ${n} change${n === 1 ? "" : "s"} saved here` : "";
  const words = { off: "Signed out", connecting: "Connecting", sending: "Saving", synced: "Synced", offline: `Offline${held}`, lapsed: "Sign in again", table: `Sync isn't set up yet${held}`, error: `Couldn't sync${held}` };
  $("syncState").dataset.state = s.state; set($("syncState").querySelector("span"), words[s.state]); $("syncState").setAttribute("aria-label", words[s.state]);
}
$("syncState").onclick = async () => {
  const s = sync.status.state;
  if (s === "lapsed") return gate("in", "Your sign-in ran out. Your changes are safe here and will be sent once you're back in.");
  await sync.sync(); const after = sync.status.state;
  toast({ synced: "Everything is synced.", offline: "Can't reach the server. Changes are saved here and will go up by themselves.", table: "The database still needs its update (schema-05-records.sql). Changes are saved here until then.", error: "The server refused the sync. Changes are saved here." }[after] ?? "Syncing.");
};
let toastTimer; const toastBox = $("toast"); // held, because redrawing a dialog throws out whatever is inside it
function toast(text, action = "", fn) {
  const t = toastBox; const host = $("settings").open ? $("settings") : $("admin").open ? $("admin") : document.body; if (t.parentNode !== host) host.append(t);
  t.hidden = true; void t.offsetWidth; t.hidden = false; set(t.querySelector("span"), text); const b = t.querySelector("button"); b.textContent = action; b.onclick = () => { t.hidden = true; fn?.(); };
  clearTimeout(toastTimer); toastTimer = setTimeout(() => { t.hidden = true; }, action ? 8000 : 4500);
}
addEventListener("keydown", (e) => {
  if (!booted || gated || $("exports").matches(":popover-open") || e.metaKey || e.ctrlKey || e.altKey || e.repeat && !e.key.startsWith("Arrow") || $("settings").open || $("admin").open || e.target.matches?.("input, select")) return;
  const k = e.key.toLowerCase();
  if (k === "s") view === "now" ? openBook() : closeBook();
  else if (k === "c") model.clock(job.id) ? clockOut(job) : clockIn(job);
  else if (k === "p") model.togglePause(job.id);
  else if (k === "t") view === "now" ? goDay(0) : $("current").onclick();
  else if (k === "escape" && view === "book") closeBook();
  else if (k === "arrowleft" || k === "arrowright") { const d = k === "arrowleft" ? -1 : 1; view === "now" ? goDay(Math.round(fly.to) + d) : job.cycle !== "contract" && (d < 0 || !$("next").disabled) && step(d); }
  else return; e.preventDefault();
});

let gated = false, mode = "in";
function gate(m, note = "") {
  gated = true; mode = m; document.body.classList.add("gated"); document.body.classList.remove("booting"); $("gate").hidden = false; $("gateErr").textContent = "";
  $("gateTitle").textContent = { in: "Sign in to your hours", up: "Create a new account", invite: "Enter your invite code" }[m];
  $("gateNote").textContent = m === "invite" ? `Signed in as ${api.user?.email}. The clinic gives out the codes.` : note || (m === "up" ? "For someone who doesn't have one yet. You'll need an invite code next." : "");
  $("doors").hidden = m === "invite"; for (const b of $("doors").children) b.setAttribute("aria-pressed", b.dataset.door === m);
  $("gateFields").hidden = m === "invite"; $("gateFields").querySelectorAll("input").forEach((i) => { i.disabled = m === "invite"; });
  $("againRow").hidden = m !== "up"; $("again").disabled = m !== "up"; $("again").value = ""; $("gateSwap").hidden = m !== "invite"; $("gateInvite").hidden = m !== "invite";
  $("password").autocomplete = m === "up" ? "new-password" : "current-password"; $("password").minLength = m === "up" ? 8 : 1;
  $("gateGo").textContent = { in: "Sign in", up: "Create account", invite: "Continue" }[m];
  // Behind the form: a made-up month, never anybody's real one.
  S.dial = phone.matches ? { x: innerWidth * .62, y: innerHeight * .24, r: innerHeight * .15 } : { x: innerWidth * .6, y: innerHeight * .52, r: innerHeight * .34 };
  const r = (i) => { const x = Math.sin(i * 91.7) * 9999; return x - Math.floor(x); };
  dayMarks = Array.from({ length: 40 }, (_, i) => -i).filter((n) => !S.weekend(n) || r(-n) > .8).map((n) => { const a = 8 + r(-n) * 4, w = 3 + r(40 - n) * 6; return { n, a, b: a + w, worked: w, lane: r(9 - n) > .72 ? 1 : 0, color: COLORS[r(9 - n) > .72 ? 1 : 0], job: "", row: null }; }).sort((a, b) => a.n - b.n);
  S.live = []; dirty = true; windUp();
}
$("gateSwap").onclick = () => { api.signOut(); gate("in"); };
$("doors").onclick = (e) => { const d = e.target.dataset.door; if (d && d !== mode) { $("password").value = ""; gate(d); } };
$("gateForm").onsubmit = async (e) => {
  e.preventDefault(); $("gateErr").textContent = "";
  if (mode === "up" && $("again").value !== $("password").value) { $("gateErr").textContent = "The two passwords don't match."; return; }
  $("gateGo").disabled = true;
  try {
    if (mode === "invite") { if (!(await api.redeem($("invite").value.trim()))) throw new Error("That code didn't work. Check it and try again."); }
    else await (mode === "up" ? api.signUp : api.signIn)($("email").value.trim(), $("password").value);
    await enter();
  } catch (err) {
    const t = err.message || ""; $("gateErr").textContent = err instanceof Unreachable ? "Can't reach the server. Check your connection and try again." : /invalid login/i.test(t) ? "No account matches that email and password. Check both, or choose Create account if you're new." : /already registered/i.test(t) ? "That email already has an account. Sign in instead." : t || "Something went wrong. Try again.";
  } finally { $("gateGo").disabled = false; $("password").value = $("again").value = ""; }
};
function signOut() {
  const n = sync.status.waiting;
  if (n && !confirm(`${n} change${n === 1 ? " hasn't" : "s haven't"} been sent yet and will be lost. Sign out anyway?`)) return;
  sync.close({ forget: true }); api.signOut(); location.reload();
}

let intro = false;
function windUp() {
  if (intro || calm.matches) return; intro = true;
  const from = -Math.min(24, Math.max(9, -Math.min(0, dayMarks[0]?.n ?? 0)));
  S.focus = from; fly.to = from; tween(2100, (k) => { if (fly.down || performance.now() - lastInput < 80 && k > .2) return; S.focus = fly.to = from * (1 - easeOut(k)); }, () => { if (!fly.down) goDay(Math.round(fly.to)); shock([.6, .8, 1], .55); });
}
async function enter() {
  let member = true;
  try { member = await api.isMember(); }
  catch (e) { if (e instanceof LoginRejected) return gate("in"); /* offline: open what is saved here */ }
  if (!member) return gate("invite");
  gated = false; document.body.classList.remove("gated"); $("gate").hidden = true; booted = true;
  const first = sync.open(api.user.id); store.set("email", api.user.email);
  if (!jobs.length) await first;
  // Only a genuinely new account gets a starter employer. If the server could
  // not be read, inventing one would add a duplicate to a real account.
  if (!model.jobs({ archived: true }).length && sync.status.state === "synced") { model.addJob("My job"); openSettings(); }
  document.body.classList.remove("booting"); changed(); layout(); windUp(); askRole();
  if (!jobs.length) toast("Can't load your hours yet. This page will fill in once it reaches the server.");
}
let queued = false;
function changed() { if (queued) return; queued = true; queueMicrotask(() => { queued = false; if (!booted || gated) return;
  jobs = model.jobs(); job = jobs.find((j) => j.id === chosen) ?? jobs.find((j) => model.clock(j.id)) ?? jobs[0] ?? null;
  $("dial").style.visibility = $("tally").style.visibility = job ? "" : "hidden"; if (!job) return;
  S.dim = null; fly.min = Math.max(-730, Math.min(-13, ...jobs.map((j) => { const d = model.days(j.id)[0]; return d ? indexOf(d.date) : 0; })));
  remark(); dialShape = ""; showDial(); showDock(); showTally(); if (view === "book") showBook();
}); }

/** For checks: reach the insides without exporting them to the page. */
if (location.hostname === "localhost") window.hours = { S, model, sync, api, fly, scene, draw: () => { dirty = true; }, frameNow: () => frame(performance.now()) };

$("email").value = store.get("email") ?? "";
layout(); requestAnimationFrame(loop);
api.user ? enter() : gate("in");
