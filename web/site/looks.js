// The looks you can pick in Settings. The page's own colours are in style.css
// under [data-look]; here is what the 3D scene and the employers use.
const rgb = (h) => [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16) / 255);
const six = (s) => s.split(" ").map(rgb);
// Same six slots in every look, so an employer keeps its kind of colour.
const BRIGHT = [[.11, .66, .91], [.95, .71, .26], [.25, .76, .58], [.82, .45, .78], [.95, .50, .38], [.50, .60, .95]];

// sky: top, middle, bottom, stars, night. Without it, the sky follows the hour.
export const LOOKS = {
  sky: { name: "Sky", bar: "#141a56", jobs: BRIGHT, scene: {} },
  black: { name: "Black", bar: "#000000", jobs: six("19c3ff ffb800 1fe08a f06bff ff6a4d 8f9dff"),
    scene: { sky: ["000000", "000000", "000000", 0, 1], glow: 1.5, glare: .35, sunlight: [.3, .34, .45] } },
  sunset: { name: "Sunset", bar: "#2a0f4a", jobs: six("ffd36b ff9f7a 8fe3c4 ff9fd0 ffffff b9b4ff"),
    scene: { sky: ["2a0f4a", "7a2352", "b8492f", .25, .35], sunlight: [1, .55, .3], line: [1, .86, .78] } },
  forest: { name: "Forest", bar: "#03130f", jobs: six("5fe0b0 f4c95d a6e35f e59be0 ff9a76 8fc0ff"),
    scene: { sky: ["03130f", "0b352d", "14564a", .8, 1], band: 1.7, sunlight: [.25, .7, .5], line: [.8, 1, .92] } },
  paper: { name: "Paper", bar: "#f7fafd", jobs: six("0a6cab a15a00 1b7a4e 9a3f93 bf4128 4455c0"),
    scene: { sky: ["f7fafd", "eff4fa", "dde8f4", 0, 0], light: 1, band: 0, glow: 0, glare: 0, matte: .35, line: [.32, .40, .62], disc: [.96, .66, .12] } },
  poster: { name: "Poster", bar: "#ffc91f", jobs: six("1840c4 c4200f 0a6b3d 7a1fa0 17130a 8a3d0c"),
    scene: { sky: ["ffc91f", "ffc91f", "ffc91f", 0, 0], light: 1, band: 0, glow: 0, glare: 0, matte: 1, line: [.09, .07, .04], disc: [.77, .13, .06] } },
};
const css = (c) => `rgb(${c.map((x) => Math.round(x * 255)).join(" ")})`;
let made = 0;
/** A small picture of a look for its button. */
export function picture(l) {
  const [t, m, b] = l.scene.sky ?? ["0d4394", "20205f", "443a90"], id = `lk${made++}`, line = css(l.scene.line ?? [.85, .92, 1]);
  return `<svg viewBox="0 0 120 72" aria-hidden="true"><defs><linearGradient id="${id}" x2="0" y2="1"><stop stop-color="#${t}"/><stop offset=".5" stop-color="#${m}"/><stop offset="1" stop-color="#${b}"/></linearGradient></defs>
    <rect width="120" height="72" fill="url(#${id})"/><g fill="none" stroke-linecap="round"><circle cx="46" cy="36" r="23" stroke="${line}" stroke-opacity=".6"/><circle cx="70" cy="33" r="17" stroke="${line}" stroke-opacity=".4"/><circle cx="88" cy="31" r="12" stroke="${line}" stroke-opacity=".3"/>
    <path d="M46 13a23 23 0 0 1 23 23" stroke="${css(l.jobs[0])}" stroke-width="6"/><path d="M58 21a17 17 0 0 1 28 6" stroke="${css(l.jobs[0])}" stroke-width="4"/><path d="M98 38a12 12 0 0 1-9 5" stroke="${css(l.jobs[1])}" stroke-width="4"/></g></svg>`;
}
