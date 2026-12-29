// Numerals drawn with one line each, so any digit can bend into any other.
// Each is the same number of points along its stroke; changing "3" to "4" is
// moving the points.

const N = 40, W = 62, SVG = "http://www.w3.org/2000/svg";
const STROKES = {
  0: "M30 3 C10 3 5 24 5 50 C5 76 10 97 30 97 C50 97 55 76 55 50 C55 24 50 3 30 3",
  1: "M12 22 C22 18 30 12 34 3 L34 34 L34 66 L34 97",
  2: "M7 27 C7 11 17 3 30 3 C44 3 53 12 53 26 C53 46 24 66 6 97 L55 97",
  3: "M9 14 C14 7 21 3 30 3 C43 3 51 11 51 24 C51 38 41 46 26 47 C43 47 55 56 55 71 C55 87 44 97 29 97 C18 97 10 92 5 82",
  4: "M43 97 L43 50 L43 3 L4 71 L57 71",
  5: "M50 3 L14 3 L10 44 C16 38 23 36 31 36 C46 36 55 48 55 65 C55 85 44 97 28 97 C18 97 10 93 5 84",
  6: "M47 9 C42 5 37 3 32 3 C14 3 5 24 5 58 C5 83 14 97 30 97 C45 97 55 85 55 67 C55 50 46 39 32 39 C18 39 8 49 5 64",
  7: "M5 3 L55 3 C40 32 26 62 21 97",
  8: "M30 46 C18 42 10 36 10 24 C10 11 18 3 30 3 C42 3 50 11 50 24 C50 36 42 42 30 46 C15 51 5 58 5 72 C5 88 15 97 30 97 C45 97 55 88 55 72 C55 58 45 51 30 46",
  9: "M13 91 C18 95 23 97 28 97 C46 97 55 76 55 42 C55 17 46 3 30 3 C15 3 5 15 5 33 C5 50 14 61 28 61 C42 61 52 51 55 36",
  "-": "M12 52 L22 52 L38 52 L48 52",
};
const cache = {};
function points(ch) {
  if (cache[ch]) return cache[ch];
  const p = document.createElementNS(SVG, "path"); p.setAttribute("d", STROKES[ch] ?? STROKES["-"]);
  const len = p.getTotalLength();
  return cache[ch] = Array.from({ length: N }, (_, i) => { const q = p.getPointAtLength(len * i / (N - 1)); return [q.x, q.y]; });
}
const line = (pts) => "M" + pts.map(([x, y]) => `${x.toFixed(1)} ${y.toFixed(1)}`).join("L");
const still = () => matchMedia("(prefers-reduced-motion: reduce)").matches;

/** An <svg> readout. set("1:04:09") morphs whichever digits changed. */
export function createDigits(host, { weight = 7.5, small = 0 } = {}) {
  const svg = document.createElementNS(SVG, "svg"); svg.setAttribute("aria-hidden", "true"); svg.classList.add("digits");
  host.append(svg);
  let cells = [], shape = "", raf = 0;

  function build(text) {
    svg.replaceChildren(); cells = []; let x = weight / 2;
    // The last `small` digits (the seconds) are set smaller, on the same line.
    const from = small ? text.length - small - 1 : Infinity;
    [...text].forEach((ch, i) => {
      const k = i >= from ? 0.46 : 1, g = document.createElementNS(SVG, "g");
      g.setAttribute("transform", `translate(${x} ${(1 - k) * 100 + weight / 2}) scale(${k})`);
      const p = document.createElementNS(SVG, "path"); g.append(p); svg.append(g);
      p.style.setProperty("--w", weight * (k < 1 ? 1.35 : 1));
      if (k < 1) g.classList.add("sec");
      if (ch === ":" ) { p.setAttribute("d", "M8 34 L8 34.1 M8 74 L8 74.1"); p.style.setProperty("--w", weight * 1.5); x += 25 * k; }
      else if (ch === ".") { p.setAttribute("d", "M6 96 L6 96.1"); p.style.setProperty("--w", weight * 1.5); x += 20 * k; }
      else { cells[i] = { p, ch, at: points(ch), from: null, t0: 0 }; p.setAttribute("d", line(cells[i].at)); x += (W + 10) * k; }
    });
    svg.setAttribute("viewBox", `0 0 ${(x - 10 + weight).toFixed(1)} ${100 + weight}`);
  }
  function step(now) {
    let busy = false;
    for (const c of cells) if (c?.from) {
      const t = Math.min(1, (now - c.t0) / 420), e = 1 - Math.pow(1 - t, 4), to = points(c.ch);
      c.at = to.map(([x, y], i) => [c.from[i][0] + (x - c.from[i][0]) * e, c.from[i][1] + (y - c.from[i][1]) * e]);
      c.p.setAttribute("d", line(c.at));
      if (t < 1) busy = true; else c.from = null;
    }
    raf = busy ? requestAnimationFrame(step) : 0;
  }
  return {
    set(text) {
      const s = text.replace(/\d/g, "0");
      if (s !== shape) { shape = s; build(text); return; }
      const now = performance.now();
      [...text].forEach((ch, i) => { const c = cells[i];
        if (!c || c.ch === ch) return;
        c.ch = ch;
        if (still() || document.hidden) { c.at = points(ch); c.from = null; c.p.setAttribute("d", line(c.at)); }
        else { c.from = c.at; c.t0 = now; }
      });
      if (!raf && cells.some((c) => c?.from)) raf = requestAnimationFrame(step);
    },
  };
}
