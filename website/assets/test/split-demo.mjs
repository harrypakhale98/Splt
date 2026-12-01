// Checks the home page's split bar demo, and the site's colors, against the app.
//
//   node website/assets/test/split-demo.mjs
//
// split-demo-fixtures.json is written by OnboardingDemoModelTests in SpltTests: every drag position to a
// quarter of a percent and every split the one percent steps reach, as the welcome tour computes them.
// The script in website/assets/split-demo.js has to land on the same weights and the same cents. The
// colors in website/assets/ink.css have to be the app's own, read from its Swift source. Needs Node 18.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const site = join(here, "..", "..");
const repo = join(site, "..");
const read = (path) => readFileSync(path, "utf8");

const script = read(join(site, "assets", "split-demo.js"));
const fixtures = JSON.parse(read(join(here, "split-demo-fixtures.json")));
const home = read(join(site, "index.html"));
const layout = read(join(site, "_layouts", "default.html"));

// the script hands its arithmetic to `module` when there is no page, so it can be checked here
const sandbox = { module: { exports: {} }, Intl, BigInt, Math, Number, Array, Set };
vm.runInNewContext(script, sandbox);
const demo = sandbox.module.exports;

let failures = 0;
function check(name, body) {
  try {
    body();
    console.log(`ok   ${name}`);
  } catch (error) {
    failures += 1;
    console.log(`FAIL ${name}\n     ${error.message}`);
  }
}
const plain = (value) => JSON.parse(JSON.stringify(value));

// MARK: The arithmetic

check("the sample is the tour's: $120 with Sam, you in pine and Sam in cobalt", () => {
  assert.equal(fixtures.currency, "USD");
  assert.equal(fixtures.total, 12000);
  assert.equal(demo.money(fixtures.total), fixtures.totalText);
  assert.ok(home.includes(`data-total="${fixtures.total}"`));
  assert.ok(home.includes(`data-friend="${fixtures.friend}"`));
  assert.ok(home.includes(`</span>${fixtures.totalText}</p>`), "the hero shows the total");
  assert.deepEqual(fixtures.hues, [5, 7]);
  const css = read(join(site, "assets", "site.css"));
  assert.ok(css.includes(".seg.you { background: var(--p5)"));
  assert.ok(css.includes(".seg.friend { background: var(--p7)"));
  assert.equal(demo.minimumSegment(2, demo.SCALE), fixtures.minimum);
});

check("it starts as the app does: an equal split, in money", () => {
  const weights = demo.equalWeights(2, demo.SCALE);
  assert.deepEqual(plain(weights), fixtures.equal.weights);
  const shares = demo.shares("equal", weights, fixtures.total);
  assert.deepEqual(plain(shares), fixtures.equal.shares);
  assert.deepEqual(plain(shares.map(demo.money)), fixtures.equal.amounts);
});

check(`every drag lands where the app's does (${fixtures.drags.length} positions)`, () => {
  for (const entry of fixtures.drags) {
    const result = demo.dragDivider(0, entry.fraction, demo.equalWeights(2, demo.SCALE));
    assert.deepEqual(plain(result.weights), entry.weights, `at ${entry.fraction}`);
    assert.equal(result.snapped, entry.snapped, `snap at ${entry.fraction}`);
  }
});

check(`every split costs what the app says (${fixtures.steps.length} splits)`, () => {
  for (const state of fixtures.steps) {
    const shares = demo.shares("percentage", state.weights, fixtures.total);
    assert.deepEqual(plain(shares), state.shares, `at ${state.weights}`);
    assert.deepEqual(plain(shares.map(demo.money)), state.amounts);
    assert.deepEqual(plain(state.weights.map(demo.percent)), state.percents);
  }
});

check("a step moves one percent, and stops where the app stops", () => {
  const steps = fixtures.steps;
  for (let index = 0; index + 1 < steps.length; index += 1) {
    assert.deepEqual(plain(demo.nudge(0, 100, steps[index].weights)), steps[index + 1].weights);
    assert.deepEqual(plain(demo.nudge(0, -100, steps[index + 1].weights)), steps[index].weights);
  }
  assert.deepEqual(plain(demo.nudge(0, -100, steps[0].weights)), steps[0].weights);
  assert.deepEqual(plain(demo.nudge(0, 100, steps.at(-1).weights)), steps.at(-1).weights);
});

check("cents always add up, rounding as the app's allocator does", () => {
  assert.deepEqual(plain(demo.allocate(100, [1, 1, 1])), [34, 33, 33]);
  assert.deepEqual(plain(demo.allocate(-100, [1, 1, 1])), [-34, -33, -33]);
  assert.deepEqual(plain(demo.allocate(1001, [3333, 3333, 3334])), [334, 333, 334]);
  assert.deepEqual(plain(demo.allocate(5, [0, 0])), [0, 0]);
});

check("the drawn bar keeps a narrow segment grabbable and maps back to the real split", () => {
  const shape = demo.layout([300, 9700], 400);
  assert.equal(shape.widths[0], 28);
  assert.equal(shape.widths[0] + shape.widths[1], 400);
  assert.equal(demo.fractionForX(shape, 28), 0.03);
  assert.equal(demo.fractionForX(shape, 0), 0);
  assert.equal(demo.fractionForX(shape, 400), 1);
});

// MARK: The page without the script

check("the three set splits on the page show the app's numbers", () => {
  const options = [...home.matchAll(/<div class="splitbar" data-weights="(\d+),(\d+)">([\s\S]*?)<\/div>\s*<p class="share"><span>[^<]*<\/span><span class="figure">([^<]+)<\/span>/g)];
  assert.equal(options.length, 3);
  for (const [, you, friend, body, share] of options) {
    const weights = [Number(you), Number(friend)];
    const equal = you === friend;
    const state = equal ? fixtures.equal : fixtures.steps.find((entry) => entry.weights[0] === weights[0]);
    assert.ok(state, `no fixture for ${weights}`);
    const labels = [...body.matchAll(/<span class="value">([^<]+)<\/span>/g)].map((match) => match[1]);
    assert.deepEqual(labels, equal ? state.amounts : state.percents, `labels at ${weights}`);
    assert.equal(share, state.amounts[1], `Sam's share at ${weights}`);
    assert.ok(body.includes(`w${weights[0] / 100}"`) && body.includes(`w${weights[1] / 100}"`), "segment widths");
  }
});

// MARK: What the script may do

check("only a page that names a script may run one, and only from this site", () => {
  const csp = layout.match(/http-equiv="Content-Security-Policy" content="([^"]+)"/)[1];
  assert.ok(csp.startsWith("default-src 'none';"));
  assert.ok(/\{% if page\.script %\} script-src 'self'; require-trusted-types-for 'script';\{% endif %\}/.test(csp));
  assert.ok(!/https?:|\*|unsafe/.test(csp), "no hosts, wildcards or unsafe sources");
  assert.ok(/^script: \/assets\/split-demo\.js$/m.test(home), "the home page names its script");
  for (const page of ["support.md", "privacy.md", "404.html"]) {
    assert.ok(!/^script:/m.test(read(join(site, page))), `${page} runs no script`);
  }
});

check("the script never writes HTML, stores anything or talks to the network", () => {
  for (const banned of [
    "innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(", "new Function",
    "localStorage", "sessionStorage", "indexedDB", "document.cookie", "fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket",
  ]) {
    assert.ok(!script.includes(banned), `uses ${banned}`);
  }
});

// MARK: Colors

check("ink.css has the app's colors, light and dark", () => {
  const css = read(join(site, "assets", "ink.css"));
  const ink = read(join(repo, "Shared", "Design", "InkAndType.swift"));
  const palette = read(join(repo, "Splt", "DesignSystem", "PersonPalette.swift"));
  const [light, dark] = css.split("@media (prefers-color-scheme: dark)");
  const token = (block, name) => {
    const match = block.match(new RegExp(`--${name}:\\s*#([0-9A-Fa-f]{6})`));
    assert.ok(match, `--${name} is missing`);
    return match[1].toUpperCase();
  };
  for (const name of ["paper", "sheet", "text", "secondary", "tertiary", "hairline", "owed", "owe"]) {
    const match = ink.match(new RegExp(`static let ${name} = dynamic\\(light: 0x([0-9A-F]{6}), dark: 0x([0-9A-F]{6})\\)`));
    assert.ok(match, `Ink.${name} not found in InkAndType.swift`);
    assert.equal(token(light, name), match[1], `--${name} in light`);
    assert.equal(token(dark, name), match[2], `--${name} in dark`);
  }
  const hues = [...palette.matchAll(/\(0x([0-9A-F]{6}), 0x([0-9A-F]{6})\), \/\/ ?\w+|\(0x([0-9A-F]{6}), 0x([0-9A-F]{6})\)\s+\/\/ ?\w+/g)]
    .map((match) => [match[1] ?? match[3], match[2] ?? match[4]]);
  assert.equal(hues.length, 12, "twelve person colors");
  hues.forEach(([lightHex, darkHex], index) => {
    assert.equal(token(light, `p${index}`), lightHex, `--p${index} in light`);
    assert.equal(token(dark, `p${index}`), darkHex, `--p${index} in dark`);
  });
  const themes = [...layout.matchAll(/name="theme-color" content="#([0-9A-F]{6})"/g)].map((match) => match[1]);
  assert.deepEqual(themes, [token(light, "paper"), token(dark, "paper")], "theme-color is the paper");
});

if (failures > 0) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
