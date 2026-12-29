// Renders the fortnight as a PNG, the way the Mac app does — an image you can
// paste straight into a message, which a CSV or a spreadsheet cannot be.
//
// Drawn on a canvas rather than screenshotting the page: the page is a live,
// responsive interface, and what belongs in a timesheet is a fixed document.

import { sheetRows, extraNames } from "./exports.js";

const INK = "#1B2C3A", SOFT = "#7A8B96", RULE = "#C8D4DC";
const PAPER = "#FFFFFF", BAND = "#F0F4F7", BLUE = "#1DA9E8";
const MONO = '"SF Mono", ui-monospace, Menlo, Consolas, monospace';
const HEAD = 'Arial, "Helvetica Neue", sans-serif';

export function buildPNG(period, ctx) {
  const { settings, summary, monthDayYear, plain, hours2 } = ctx;
  const rows = sheetRows(period);
  const names = extraNames(period);
  const code = settings.currencyCode;

  // Columns, in drawing order. Width is fixed per column so the numbers line
  // up in a vertical rule the eye can follow.
  const cols = [
    { key: "date",   label: "DATE",   w: 104, align: "left"  },
    { key: "weekday",label: "DAY",    w: 52,  align: "left"  },
    { key: "start",  label: "IN",     w: 64,  align: "right" },
    { key: "end",    label: "OUT",    w: 64,  align: "right" },
    { key: "span",   label: "SPAN",   w: 66,  align: "right" },
    { key: "worked", label: "WORKED", w: 76,  align: "right" },
    { key: "adjusted", label: "ADJ",  w: 46,  align: "left"  },
    { key: "pay",    label: `PAY`,    w: 88,  align: "right" },
    ...names.map(n => ({ key: `x:${n}`, label: n.toUpperCase(), w: 88, align: "right" })),
    { key: "total",  label: "DAY TOTAL", w: 96, align: "right" },
  ];

  const PAD = 28, ROW = 30, HEADER = 150;
  const width = PAD * 2 + cols.reduce((a, c) => a + c.w, 0);
  const notes = rows.filter(r => r.note);
  const height = HEADER + ROW * (rows.length + 2) + 120 + (notes.length ? 30 + notes.length * 20 : 0);

  const scale = 2;                       // legible when pasted, and on retina
  const cv = document.createElement("canvas");
  cv.width = width * scale;
  cv.height = height * scale;
  const g = cv.getContext("2d");
  g.scale(scale, scale);
  g.textBaseline = "middle";

  g.fillStyle = PAPER;
  g.fillRect(0, 0, width, height);

  // --- header ---------------------------------------------------------------
  g.fillStyle = INK;
  g.font = `700 26px ${HEAD}`;
  g.fillText("TIMESHEET", PAD, 40);
  g.font = `14px ${MONO}`;
  const range = `${monthDayYear(period.start)} – ${monthDayYear(period.end)}`;
  g.textAlign = "right";
  g.fillText(range, width - PAD, 40);
  g.textAlign = "left";

  const meta = [
    ["NAME", settings.yourName || "—"],
    ["PAY TYPE", settings.payType[0].toUpperCase() + settings.payType.slice(1)],
    ["RATE", `${plain(settings.rate)} ${code} per ${({hourly:"hour",daily:"day",monthly:"month"})[settings.payType]}`],
    ["GENERATED", monthDayYear(new Date())],
  ];
  let mx = PAD;
  for (const [k, v] of meta) {
    g.fillStyle = SOFT; g.font = `700 9px ${HEAD}`;
    g.fillText(k, mx, 74);
    g.fillStyle = INK; g.font = `12px ${MONO}`;
    g.fillText(v, mx, 92);
    mx += Math.max(g.measureText(v).width, 70) + 34;
  }

  // --- table ----------------------------------------------------------------
  let y = HEADER - 40;
  g.fillStyle = INK;
  g.fillRect(PAD, y, width - PAD * 2, 2);

  y += 20;
  let x = PAD;
  g.fillStyle = SOFT; g.font = `700 9px ${HEAD}`;
  for (const c of cols) {
    g.textAlign = c.align;
    g.fillText(c.label, c.align === "right" ? x + c.w - 8 : x, y);
    x += c.w;
  }
  g.textAlign = "left";
  y += 14;
  g.fillStyle = RULE;
  g.fillRect(PAD, y, width - PAD * 2, 1);

  const cell = (r, c) => {
    if (c.key.startsWith("x:")) {
      const v = r.extras[c.key.slice(2)];
      return v == null ? "" : plain(v);
    }
    if (c.key === "pay" || c.key === "total") return plain(r[c.key]);
    return r[c.key] ?? "";
  };

  rows.forEach((r, i) => {
    const top = y + i * ROW;
    if (i % 2 === 1) { g.fillStyle = BAND; g.fillRect(PAD, top, width - PAD * 2, ROW); }
    let cx = PAD;
    for (const c of cols) {
      const text = cell(r, c);
      const bold = c.key === "worked" || c.key === "total";
      g.font = `${bold ? 700 : 400} 13px ${MONO}`;
      g.fillStyle = (c.key === "span" || c.key === "weekday" || c.key === "adjusted") ? SOFT : INK;
      g.textAlign = c.align;
      g.fillText(text, c.align === "right" ? cx + c.w - 8 : cx, top + ROW / 2);
      cx += c.w;
    }
    g.textAlign = "left";
    g.fillStyle = RULE;
    g.fillRect(PAD, top + ROW, width - PAD * 2, 1);
  });

  // --- totals ---------------------------------------------------------------
  let ty = y + rows.length * ROW;
  g.fillStyle = INK;
  g.fillRect(PAD, ty, width - PAD * 2, 1.5);
  ty += ROW / 2 + 2;
  let tx = PAD;
  for (const c of cols) {
    let text = "";
    if (c.key === "date") text = "TOTAL";
    else if (c.key === "worked") text = hours2(summary.workedMinutes);
    else if (c.key === "pay") text = plain(summary.basePay);
    else if (c.key === "total") text = plain(summary.total);
    else if (c.key.startsWith("x:")) {
      const n = c.key.slice(2);
      text = plain((summary.extras.find(e => e.name === n) || { amount: 0 }).amount);
    }
    if (text) {
      g.font = `700 13px ${MONO}`;
      g.fillStyle = INK;
      g.textAlign = c.align;
      g.fillText(text, c.align === "right" ? tx + c.w - 8 : tx, ty);
    }
    tx += c.w;
  }
  g.textAlign = "left";

  // --- amount due -----------------------------------------------------------
  let sy = ty + 34;
  g.fillStyle = INK; g.fillRect(PAD, sy - 14, width - PAD * 2, 2);
  g.font = `12px ${MONO}`; g.fillStyle = SOFT;
  g.fillText(`Days worked  ${summary.daysWorked}`, PAD, sy + 12);
  g.fillText(`Hours worked  ${hours2(summary.workedMinutes)}`, PAD, sy + 32);
  g.textAlign = "right";
  g.fillStyle = SOFT; g.font = `700 12px ${HEAD}`;
  g.fillText("AMOUNT DUE", width - PAD - 150, sy + 24);
  g.fillStyle = BLUE; g.font = `700 24px ${MONO}`;
  g.fillText(`${code} ${plain(summary.total)}`, width - PAD, sy + 24);
  g.textAlign = "left";

  // --- notes ----------------------------------------------------------------
  if (notes.length) {
    let ny = sy + 66;
    g.fillStyle = SOFT; g.font = `700 9px ${HEAD}`;
    g.fillText("NOTES", PAD, ny);
    g.font = `12px ${MONO}`;
    notes.forEach((r, i) => {
      g.fillStyle = SOFT; g.fillText(r.date, PAD, ny + 20 + i * 20);
      g.fillStyle = INK;  g.fillText(r.note, PAD + 110, ny + 20 + i * 20);
    });
  }

  return cv;
}

export function downloadPNG(period, ctx) {
  const canvas = buildPNG(period, ctx);
  return new Promise((resolve) => {
    canvas.toBlob((blob) => { ctx.download(`timesheet-${ctx.isoDay(period.start)}.png`, blob); resolve(); }, "image/png");
  });
}
