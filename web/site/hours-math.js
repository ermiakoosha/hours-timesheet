// Pay maths for Hours — the single source of truth shared by the web app,
// and kept in step with the Swift PayMath by web/check.mjs.
//
// EXTRACTED from hours.html's MATH block. Do not edit one without the other;
// check.mjs asserts they agree, and both are checked against the Mac app.

//        and asserts it produces the same figures as the Swift PayMath.
// ===========================================================================

const PERIOD_LENGTH = 14;

/** Round half away from zero, with a nudge so 83.325 does not fall to 83.32
 *  the way raw binary floats do. Mirrors NSDecimalRound(.plain). */
function round2(x) {
  const s = x < 0 ? -1 : 1;
  return s * Math.floor(Math.abs(x) * 100 + 0.5 + 1e-9) / 100;
}

function startOfDay(d) { return new Date(d.getFullYear(), d.getMonth(), d.getDate()); }
function addDays(d, n) { return new Date(d.getFullYear(), d.getMonth(), d.getDate() + n); }
function daysInMonth(d) { return new Date(d.getFullYear(), d.getMonth() + 1, 0).getDate(); }
function dayDiff(a, b) {
  return Math.round((startOfDay(b) - startOfDay(a)) / 86400000);
}
function floorDiv(a, b) {
  const q = Math.trunc(a / b);
  return (a % b !== 0 && (a < 0) !== (b < 0)) ? q - 1 : q;
}

/** The period containing `date`, tiling out from the anchor in 14-day steps. */
function periodContaining(date, anchor) {
  const start = addDays(startOfDay(anchor), floorDiv(dayDiff(anchor, date), PERIOD_LENGTH) * PERIOD_LENGTH);
  return { start, end: addDays(start, PERIOD_LENGTH - 1) };
}
function periodDays(p) {
  const out = [];
  for (let i = 0; i < PERIOD_LENGTH; i++) out.push(addDays(p.start, i));
  return out;
}

/** end - start in minutes, treating an earlier end as crossing midnight. */
function spanMinutes(day) {
  if (!day.start || !day.end) return null;
  let m = Math.round((new Date(day.end) - new Date(day.start)) / 60000);
  if (m < 0) m += 24 * 60;
  return m;
}
function workedMinutes(day) {
  if (day.workedMinutesOverride != null) return Math.max(0, day.workedMinutesOverride);
  const s = spanMinutes(day);
  return s == null ? 0 : s;
}
function isWorked(day) { return workedMinutes(day) > 0; }
function overrideDiffersFromSpan(day) {
  const s = spanMinutes(day);
  return day.workedMinutesOverride != null && s != null && day.workedMinutesOverride !== s;
}
function hasAnyData(day) {
  return !!(day.start || day.end || day.workedMinutesOverride != null ||
            (day.extras && day.extras.length) || (day.note && day.note.length));
}
function extrasTotal(day) {
  return (day.extras || []).reduce((t, e) => t + Number(e.amount || 0), 0);
}

/** Rate units for one day, by pay type. Matches PayMath.units. */
function unitsFor(day, payType) {
  if (payType === "hourly") return workedMinutes(day) / 60;
  if (payType === "daily") return isWorked(day) ? 1 : 0;
  if (payType === "monthly") return isWorked(day) ? 1 / daysInMonth(new Date(day.date)) : 0;
  return 0;
}
function basePay(day, settings) {
  return Number(settings.rate || 0) * unitsFor(day, settings.payType);
}
function dayTotal(day, settings) {
  return round2(basePay(day, settings) + extrasTotal(day));
}

/** Period totals. Sums units first and rounds once, like the Swift version. */
function summarise(days, settings) {
  let mins = 0, worked = 0, units = 0;
  const byName = new Map();
  for (const d of days) {
    mins += workedMinutes(d);
    if (isWorked(d)) worked++;
    units += unitsFor(d, settings.payType);
    for (const e of (d.extras || [])) {
      const cur = byName.get(e.name) || { name: e.name, count: 0, amount: 0 };
      cur.count++; cur.amount += Number(e.amount || 0);
      byName.set(e.name, cur);
    }
  }
  const extras = [...byName.values()].map(e => ({ ...e, amount: round2(e.amount) }));
  const base = round2(Number(settings.rate || 0) * units);
  const extraSum = round2(extras.reduce((t, e) => t + e.amount, 0));
  return {
    workedMinutes: mins,
    workedHours: round2(mins / 60),
    daysWorked: worked,
    units,
    basePay: base,
    extras,
    extrasTotal: extraSum,
    total: round2(base + extraSum)
  };
}

export { PERIOD_LENGTH, round2, startOfDay, addDays, daysInMonth, dayDiff,
         periodContaining, periodDays, spanMinutes, workedMinutes, isWorked,
         overrideDiffersFromSpan, hasAnyData, extrasTotal, unitsFor, basePay,
         dayTotal, summarise };
