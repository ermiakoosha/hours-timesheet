// Timesheet exports for the account app: CSV, a real .xlsx, and print-to-PDF.
//
// Lifted verbatim from hours.html's export block so the two cannot drift in
// what they produce — web/export-drift-check.mjs fails if they do. The only
// change is that the free identifiers it relied on (settings, recordedDays,
// formatters) are injected instead of being page globals, so this file has no
// dependency on either app's internals.

let ctx = null;

/** Must be called once before any export. */
export function configure(c) { ctx = c; }

const settings       = () => ctx.settings();
const recordedDays   = (p) => ctx.recordedDays(p);
const summaryFor     = (p) => ctx.summaryFor(p);
const isoDay         = (d) => ctx.isoDay(d);
const monthDayYear   = (d) => ctx.monthDayYear(d);
const clockTime      = (d) => ctx.clockTime(d);
const hours2         = (m) => ctx.hours2(m);
const plain          = (v) => ctx.plain(v);
const round2         = (v) => ctx.round2(v);
const spanMinutes    = (d) => ctx.spanMinutes(d);
const workedMinutes  = (d) => ctx.workedMinutes(d);
const overrideDiffersFromSpan = (d) => ctx.overrideDiffersFromSpan(d);
const basePay        = (d, s) => ctx.basePay(d, s);
const dayTotal       = (d, s) => ctx.dayTotal(d, s);
const download       = (n, b) => ctx.download(n, b);
const WD = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

function sheetRows(p) {
  const s = settings();
  return recordedDays(p).map(d => ({
    date: isoDay(new Date(d.date)),
    weekday: WD[new Date(d.date).getDay()],
    start: clockTime(d.start), end: clockTime(d.end),
    span: spanMinutes(d) == null ? "" : hours2(spanMinutes(d)),
    worked: hours2(workedMinutes(d)),
    adjusted: overrideDiffersFromSpan(d) ? "yes" : "",
    pay: round2(basePay(d, s)),
    extras: Object.fromEntries((d.extras || []).map(e => [e.name, Number(e.amount)])),
    total: dayTotal(d, s),
    note: d.note || ""
  }));
}
const extraNames = p => [...new Set(recordedDays(p).flatMap(d => (d.extras || []).map(e => e.name)))];

function downloadCSV(p) {
  const s = settings(), sum = summaryFor(p), names = extraNames(p);
  const q = v => `"${String(v).replace(/"/g, '""')}"`;
  const lines = [];
  lines.push(["Date", "Day", "In", "Out", "Span (h)", "Worked (h)", "Adjusted", `Pay (${s.currencyCode})`,
    ...names.map(n => `${n} (${s.currencyCode})`), `Day total (${s.currencyCode})`, "Note"].map(q).join(","));
  for (const r of sheetRows(p)) {
    lines.push([r.date, r.weekday, r.start, r.end, r.span, r.worked, r.adjusted, plain(r.pay),
      ...names.map(n => r.extras[n] != null ? plain(r.extras[n]) : ""), plain(r.total), r.note].map(q).join(","));
  }
  lines.push(["TOTAL", "", "", "", "", hours2(sum.workedMinutes), "", plain(sum.basePay),
    ...names.map(n => plain((sum.extras.find(e => e.name === n) || { amount: 0 }).amount)),
    plain(sum.total), ""].map(q).join(","));
  download(`timesheet-${isoDay(p.start)}.csv`, new Blob([lines.join("\n")], { type: "text/csv" }));
}

// --- xlsx ------------------------------------------------------------------
// Same shape as the Mac app's writer: OOXML parts in a stored-mode zip.

const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    t[i] = c >>> 0;
  }
  return t;
})();
function crc32(bytes) {
  let c = 0xFFFFFFFF;
  for (let i = 0; i < bytes.length; i++) c = CRC_TABLE[(c ^ bytes[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xFFFFFFFF) >>> 0;
}
function zipStore(files) {
  const enc = new TextEncoder();
  const chunks = [], central = [];
  let offset = 0;
  const u16 = n => [n & 255, (n >> 8) & 255];
  const u32 = n => [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, (n >>> 24) & 255];
  for (const f of files) {
    const name = enc.encode(f.path), data = enc.encode(f.text);
    const crc = crc32(data);
    const local = [...u32(0x04034b50), ...u16(20), ...u16(0), ...u16(0), ...u16(0), ...u16(0),
      ...u32(crc), ...u32(data.length), ...u32(data.length), ...u16(name.length), ...u16(0)];
    chunks.push(new Uint8Array(local), name, data);
    central.push([...u32(0x02014b50), ...u16(20), ...u16(20), ...u16(0), ...u16(0), ...u16(0), ...u16(0),
      ...u32(crc), ...u32(data.length), ...u32(data.length), ...u16(name.length),
      ...u16(0), ...u16(0), ...u16(0), ...u16(0), ...u32(0), ...u32(offset), ...name]);
    offset += local.length + name.length + data.length;
  }
  const cd = central.flat();
  const end = [...u32(0x06054b50), ...u16(0), ...u16(0), ...u16(files.length), ...u16(files.length),
    ...u32(cd.length), ...u32(offset), ...u16(0)];
  const total = offset + cd.length + end.length;
  const out = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) { out.set(c, at); at += c.length; }
  out.set(new Uint8Array(cd), at); at += cd.length;
  out.set(new Uint8Array(end), at);
  return out;
}
const xesc = s => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  .replace(/"/g, "&quot;").replace(/'/g, "&apos;");
const colName = i => { let n = "", x = i; do { n = String.fromCharCode(65 + x % 26) + n; x = Math.floor(x / 26) - 1; } while (x >= 0); return n; };

function downloadXLSX(p) {
  download(`timesheet-${isoDay(p.start)}.xlsx`,
    new Blob([buildXLSX(p)], { type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" }));
}

/** Kept separate from the download so the bytes can be checked directly. */
function buildXLSX(p) {
  const s = settings(), sum = summaryFor(p), names = extraNames(p), code = s.currencyCode;
  const T = (v, st = 0) => ({ t: "s", v, s: st });
  const N = (v, st = 4) => ({ t: "n", v, s: st });
  const E = (st = 0) => ({ t: "e", s: st });
  const rows = [];
  rows.push([T("TIMESHEET", 2)]);
  rows.push([T("Name", 1), T(s.yourName || "—")]);
  rows.push([T("Period", 1), T(`${monthDayYear(p.start)} – ${monthDayYear(p.end)}`)]);
  rows.push([T("Pay type", 1), T(s.payType[0].toUpperCase() + s.payType.slice(1))]);
  rows.push([T("Rate", 1), N(Number(s.rate)), T(`${code} per ${({ hourly: "hour", daily: "day", monthly: "month" })[s.payType]}`)]);
  rows.push([T("Generated", 1), T(monthDayYear(new Date()))]);
  rows.push([]);
  rows.push([T("Date", 3), T("Day", 3), T("In", 3), T("Out", 3), T("Span (h)", 3), T("Worked (h)", 3),
    T("Adjusted", 3), T(`Pay (${code})`, 3), ...names.map(n => T(`${n} (${code})`, 3)),
    T(`Day total (${code})`, 3), T("Note", 3)]);
  for (const r of sheetRows(p)) {
    rows.push([T(r.date), T(r.weekday), T(r.start), T(r.end),
      r.span === "" ? E() : N(Number(r.span), 6), N(Number(r.worked), 6), T(r.adjusted), N(r.pay),
      ...names.map(n => r.extras[n] != null ? N(r.extras[n]) : E()), N(r.total), T(r.note)]);
  }
  const gap = E(8);
  rows.push([T("TOTAL", 8), gap, gap, gap, gap, N(sum.workedHours, 7), gap, N(sum.basePay, 5),
    ...names.map(n => N((sum.extras.find(e => e.name === n) || { amount: 0 }).amount, 5)),
    N(sum.total, 5), gap]);
  rows.push([]);
  rows.push([T("SUMMARY", 1)]);
  rows.push([T("Days worked"), N(sum.daysWorked, 6)]);
  rows.push([T("Hours worked"), N(sum.workedHours, 6)]);
  rows.push([T("Base pay"), N(sum.basePay)]);
  for (const e of sum.extras) rows.push([T(`${e.name} (${e.count} day${e.count === 1 ? "" : "s"})`), N(e.amount)]);
  rows.push([T("AMOUNT DUE", 8), N(sum.total, 5)]);

  let sheet = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><cols>`;
  const widths = [12, 8, 8, 8, 10, 12, 10, 14, ...names.map(() => 14), 16, 26];
  widths.forEach((w, i) => sheet += `<col min="${i + 1}" max="${i + 1}" width="${w}" customWidth="1"/>`);
  sheet += `</cols><sheetData>`;
  rows.forEach((cells, ri) => {
    sheet += `<row r="${ri + 1}">`;
    cells.forEach((c, ci) => {
      const ref = colName(ci) + (ri + 1);
      if (c.t === "e") { if (c.s) sheet += `<c r="${ref}" s="${c.s}"/>`; }
      else if (c.t === "s") sheet += `<c r="${ref}" s="${c.s}" t="inlineStr"><is><t xml:space="preserve">${xesc(c.v)}</t></is></c>`;
      else sheet += `<c r="${ref}" s="${c.s}"><v>${Number(c.v)}</v></c>`;
    });
    sheet += `</row>`;
  });
  sheet += `</sheetData></worksheet>`;

  const files = [
    { path: "[Content_Types].xml", text: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>` },
    { path: "_rels/.rels", text: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>` },
    { path: "xl/workbook.xml", text: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Timesheet" sheetId="1" r:id="rId1"/></sheets></workbook>` },
    { path: "xl/_rels/workbook.xml.rels", text: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>` },
    { path: "xl/styles.xml", text: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="1"><numFmt numFmtId="164" formatCode="#,##0.00"/></numFmts><fonts count="3"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="14"/><name val="Calibri"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFEFEFEF"/><bgColor indexed="64"/></patternFill></fill></fills><borders count="3"><border><left/><right/><top/><bottom/><diagonal/></border><border><left/><right/><top/><bottom style="thin"><color rgb="FF808080"/></bottom><diagonal/></border><border><left/><right/><top style="thin"><color rgb="FF808080"/></top><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="9"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="164" fontId="1" fillId="0" borderId="2" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="164" fontId="1" fillId="0" borderId="2" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1"/><xf numFmtId="0" fontId="1" fillId="0" borderId="2" xfId="0" applyFont="1" applyBorder="1"/></cellXfs></styleSheet>` },
    { path: "xl/worksheets/sheet1.xml", text: sheet }
  ];
  return zipStore(files);
}

// --- pdf via print ---------------------------------------------------------

function printSheet(p) {
  const s = settings(), sum = summaryFor(p), names = extraNames(p), code = s.currencyCode;
  const th = t => `<th class="r">${xesc(t)}</th>`;
  let html = `<h1>TIMESHEET</h1><div class="meta">
    <span><b>${xesc(s.yourName || "—")}</b></span>
    <span>${monthDayYear(p.start)} – ${monthDayYear(p.end)}</span>
    <span>${s.payType} · ${plain(s.rate)} ${code} per ${({ hourly: "hour", daily: "day", monthly: "month" })[s.payType]}</span>
    <span>generated ${monthDayYear(new Date())}</span></div>
    <table><thead><tr><th>Date</th><th>Day</th>${th("In")}${th("Out")}${th("Span")}${th("Worked")}<th>Adj</th>${th("Pay")}
    ${names.map(n => th(n)).join("")}${th("Day total")}</tr></thead><tbody>`;
  for (const r of sheetRows(p)) {
    html += `<tr><td>${r.date}</td><td>${r.weekday}</td><td class="r">${r.start}</td><td class="r">${r.end}</td>
      <td class="r">${r.span}</td><td class="r"><b>${r.worked}</b></td><td>${r.adjusted}</td><td class="r">${plain(r.pay)}</td>
      ${names.map(n => `<td class="r">${r.extras[n] != null ? plain(r.extras[n]) : ""}</td>`).join("")}
      <td class="r"><b>${plain(r.total)}</b></td></tr>`;
  }
  html += `<tr class="tot"><td>TOTAL</td><td></td><td></td><td></td><td></td><td class="r">${hours2(sum.workedMinutes)}</td>
    <td></td><td class="r">${plain(sum.basePay)}</td>
    ${names.map(n => `<td class="r">${plain((sum.extras.find(e => e.name === n) || { amount: 0 }).amount)}</td>`).join("")}
    <td class="r">${plain(sum.total)}</td></tr></tbody></table>
    <div class="sum"><div>Days worked ${sum.daysWorked}<br>Hours worked ${hours2(sum.workedMinutes)}</div>
    <div style="text-align:right">Base pay ${plain(sum.basePay)}<br>
    ${sum.extras.map(e => `${xesc(e.name)} × ${e.count} ${plain(e.amount)}`).join("<br>")}
    <div class="due">AMOUNT DUE ${code} ${plain(sum.total)}</div></div></div>`;

  const notes = sheetRows(p).filter(r => r.note);
  if (notes.length) {
    html += `<div style="margin-top:10pt;font-size:8.5pt"><b>NOTES</b><br>` +
      notes.map(r => `${r.date} &nbsp; ${xesc(r.note)}`).join("<br>") + `</div>`;
  }
  document.getElementById("sheet").innerHTML = html;
  window.print();
}
export { sheetRows, downloadCSV, downloadXLSX, buildXLSX, printSheet, extraNames };
