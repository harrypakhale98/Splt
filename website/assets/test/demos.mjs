// Checks the home page's demos, and the site's colors, against the app.
//
//   node website/assets/test/demos.mjs
//
// The orbit, the settle moment and the sample balance link come from website/_data/sample.json, which
// WebsiteSampleTests writes from the app's own drawing code; this checks the file is whole and safe to
// put in a page, and that the page uses it.
// split-demo-fixtures.json is written by OnboardingDemoModelTests in SpltTests: every drag position to a
// quarter of a percent and every split the one percent steps reach, as the welcome tour computes them.
// The script in website/assets/split-demo.js has to land on the same weights and the same cents. The
// colors in website/assets/ink.css have to be the app's own, read from its Swift source, and so do its
// motion tokens, which motion.mjs writes from Motion.swift and SettleCeremony.swift. Needs Node 18.

import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";
import * as motion from "./motion.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const site = join(here, "..", "..");
const repo = join(site, "..");
const read = (path) => readFileSync(path, "utf8");

const script = read(join(site, "assets", "split-demo.js"));
const fixtures = JSON.parse(read(join(here, "split-demo-fixtures.json")));
const home = read(join(site, "index.html"));
const layout = read(join(site, "_layouts", "default.html"));
const sample = JSON.parse(read(join(site, "_data", "sample.json")));
const calculatorScript = read(join(site, "assets", "calculator.js"));
const calculatorPage = read(join(site, "bill-split-calculator.html"));
const guides = ["guides.md", "split-travel-expenses.md", "split-rent-with-roommates.md", "split-expenses-as-a-couple.md", "free-bill-splitting-app.md", "debt-simplification.md"];
// each calculator has its own test in assets/test, named after its script
const tools = ["bill-split-calculator.html", "split-bill-by-item.html", "who-owes-who-calculator.html", "rent-split-calculator.html", "vacation-rental-split-calculator.html"];

// the script hands its arithmetic to `module` when there is no page, so it can be checked here
const sandbox = { module: { exports: {} }, Intl, BigInt, Math, Number, Array, Set };
vm.runInNewContext(script, sandbox);
const demo = sandbox.module.exports;
const calculatorSandbox = { module: { exports: {} }, Math, Number, Array, String, Object };
vm.runInNewContext(read(join(site, "assets", "money.js")), calculatorSandbox);
vm.runInNewContext(calculatorScript, calculatorSandbox);
const calculator = calculatorSandbox.module.exports;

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
  assert.ok(/^script: \/assets\/calculator\.js$/m.test(calculatorPage), "the calculator names its script");
  for (const page of ["support.md", "privacy.md", "404.html", ...guides]) {
    assert.ok(!/^script:/m.test(read(join(site, page))), `${page} runs no script`);
  }
});

check("the scripts never write HTML, store anything or talk to the network", () => {
  for (const banned of [
    "innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(", "new Function",
    "localStorage", "sessionStorage", "indexedDB", "document.cookie", "fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket",
  ]) {
    assert.ok(!script.includes(banned), `split-demo.js uses ${banned}`);
    assert.ok(!calculatorScript.includes(banned), `calculator.js uses ${banned}`);
  }
});

// MARK: The bill split calculator

check("the calculator's shares always add up to the bill and tip, a cent apart at most", () => {
  for (const bill of [0, 1, 7, 999, 9640, 12345, 100000, 99999999]) {
    for (const points of [0, 1000, 1250, 1500, 1800, 2000, 10000]) {
      for (let people = 1; people <= calculator.MAX_PEOPLE; people += 1) {
        const { tip, total, shares } = calculator.calculate(bill, points, people);
        assert.equal(total, bill + tip);
        assert.equal(shares.length, people);
        assert.equal(shares.reduce((sum, share) => sum + share, 0), total);
        assert.ok(Math.max(...shares) - Math.min(...shares) <= 1);
        assert.ok(shares.every(Number.isSafeInteger));
      }
    }
  }
  // the worked example on the page
  assert.deepEqual(plain(calculator.calculate(9640, 1800, 4)), { bill: 9640, tip: 1735, total: 11375, shares: [2844, 2844, 2844, 2843] });
  assert.ok(calculatorPage.includes('value="96.40"') && calculatorPage.includes('value="18"') && calculatorPage.includes('value="4"'));
  assert.ok(calculatorPage.includes("$17.35") && calculatorPage.includes("$113.75") && calculatorPage.includes("$28.43"));
});

check("the calculator reads amounts in minor units, as people type them", () => {
  const cases = [["96.40", 2, 9640], ["1,234.56", 2, 123456], ["1.234,56", 2, 123456], ["12,5", 2, 1250],
    ["$40", 2, 4000], ["1,000", 2, 100000], ["1,000", 0, 1000], [".5", 2, 50], ["", 2, null], ["abc", 2, null], ["1234567890", 2, null]];
  for (const [text, digits, minor] of cases) assert.equal(calculator.parseMinor(text, digits), minor, `"${text}"`);
  for (const [text, points] of [["15", 1500], ["12.5", 1250], ["12,5", 1250], ["18%", 1800], ["", 0], ["100", 10000], ["101", null], ["x", null]]) {
    assert.equal(calculator.parsePercent(text), points, `"${text}"`);
  }
});

// MARK: What every calculator shares

const toolScripts = tools.map((page) => read(join(site, "assets", `${read(join(site, page)).match(/^script: \/assets\/([\w-]+)\.js$/m)[1]}.js`)));
const toolStyles = tools.map((page) => {
  const style = read(join(site, page)).match(/^style: (\/assets\/[\w-]+\.css)$/m);
  return style ? read(join(site, style[1])) : "";
});
const forms = tools.map((page) => read(join(site, page)).match(/<form[\s\S]*?<\/form>/)[0]);

check("every calculator reads money and words its problems the same way", () => {
  toolScripts.forEach((text, index) => {
    assert.ok(text.includes("SpltMoney.readMoney("), `${tools[index]}'s script doesn't use the shared readMoney`);
    assert.ok(!text.includes("function readMoney"), `${tools[index]}'s script reads money its own way`);
  });
  const read = (text, digits, currency = "USD", required = true) => plain(calculator.readMoney(text, digits, currency, "the amount for Cabin", required));
  assert.deepEqual(read("450.00", 2), { value: 45000 });
  assert.deepEqual(read("", 2), { value: null, problem: "Enter the amount for Cabin." });
  assert.deepEqual(read("  ", 2, "USD", false), { value: 0 });
  assert.deepEqual(read("12.5", 0, "JPY"), { value: null, problem: "Yen has no decimals." });
  assert.deepEqual(read("1,500", 0, "JPY"), { value: 1500 });
  assert.deepEqual(read("1000000000", 2), { value: 100000000000 }, "a billion is the most");
  assert.deepEqual(read("1000000000.01", 2), { value: null, problem: "That amount is too large." });
  assert.deepEqual(read("2,000,000,000", 2), { value: null, problem: "That amount is too large." });
  assert.deepEqual(read("1.234.567.890,50", 2, "EUR"), { value: null, problem: "That amount is too large." });
  assert.deepEqual(read("999999999999", 0, "JPY"), { value: null, problem: "That amount is too large." });
  assert.deepEqual(read("abc", 2), { value: null, problem: "Check the amount for Cabin." });
  assert.deepEqual(read("-5", 2), { value: null, problem: "Check the amount for Cabin." });
  assert.equal(calculator.zero(2), "0.00");
  assert.equal(calculator.zero(0), "0");
});

check("every calculator uses the shared controls, labels and live summary", () => {
  forms.forEach((form, index) => {
    const where = tools[index];
    // one live region: the short summary line
    assert.equal((form.match(/aria-live/g) || []).length, 1, `${where} has more than one live region`);
    assert.ok(/<p class="calc-detail[^"]*" data-out="detail" aria-live="polite" aria-atomic="true">/.test(form), `${where}'s summary line isn't live`);
    // groups are fieldsets with a legend, never a paragraph with a role
    assert.ok(!/role="group"/.test(form), `${where} groups with a role`);
    for (const [group] of form.matchAll(/<fieldset class="calc-group"[^>]*>\s*<legend[^>]*>/g)) assert.ok(group.includes('<legend class="sh">'), `${where}: ${group}`);
    // Add says what it adds, Remove says Remove and names the row in hidden words
    for (const [button] of form.matchAll(/<button\b[^>]*>[\s\S]*?<\/button>/g)) {
      assert.ok(/^<button[^>]*class="calc-(add|remove)"/.test(button), `${where}: ${button} isn't a shared Add or Remove`);
      if (button.includes("calc-add")) assert.ok(/>Add (Person|Item|Expense|Roommate|Guest)<\/button>$/.test(button), `${where}: ${button}`);
      else assert.ok(/>Remove<span class="hidden"> [^<]+<\/span><\/button>$/.test(button), `${where}: ${button}`);
      assert.ok(!button.includes("aria-label"), `${where}: ${button} names itself with aria-label`);
    }
    // money in the answer is the serif figure
    const answer = form.slice(form.indexOf('class="calc-result"')).replace(/<p class="calc-each">[\s\S]*?<\/p>/, "");
    for (const [cell, attributes] of answer.matchAll(/<(?:td|output|span)\b([^>]*)>[^<]*\$\d[^<]*</g)) {
      assert.ok(/class="[^"]*\bfigure\b/.test(attributes), `${where}: ${cell} isn't a figure`);
    }
  });
  for (const [index, text] of [...toolStyles, ...toolScripts, ...forms].entries()) {
    assert.ok(!/\b(who-vh|sr-only|who-button|ic-button|ic-chip|who-check|guest-add|guest-remove|rent-shares)\b/.test(text), `a page's own control class is left in file ${index}`);
  }
  for (const css of toolStyles) {
    const rules = css.replace(/\/\*[\s\S]*?\*\//g, "");
    assert.ok(!/:focus|::placeholder|accent-color|\.switch|transition|animation/.test(rules), "a page style sets a control's look");
  }
  // the placeholders count the rows
  assert.ok(forms[1].includes('placeholder="Person 1"') && forms[2].includes('placeholder="Person 1"'));
  assert.ok(forms[3].includes('placeholder="Roommate 1"') && forms[4].includes('placeholder="Guest 1"'));
});

check("site.css holds the calculators' one set of controls", () => {
  const css = read(join(site, "assets", "site.css")).replace(/\/\*[\s\S]*?\*\//g, "");
  const rule = (selector) => {
    const at = css.indexOf(`\n${selector} {`);
    assert.ok(at >= 0, `site.css has no ${selector}`);
    return css.slice(at, css.indexOf("}", at));
  };
  assert.ok(/min-height: 44px/.test(rule(".calc-add, .calc-remove")), "Add and Remove are 44px tall");
  assert.ok(/border-radius: 22px/.test(rule(".calc-add, .calc-remove")), "Add and Remove are pills");
  assert.ok(/border: \.5px solid var\(--hairline\); background: var\(--paper\)/.test(rule(".calc-add")));
  assert.ok(/border: 0; background: none; color: var\(--secondary\)/.test(rule(".calc-remove")), "Remove is quiet text");
  assert.ok(/min-height: 44px/.test(rule(".calc .calc-chip")) && /border-color: var\(--text\)/.test(rule(".calc .calc-chip:has(input:checked)")));
  assert.ok(/width: 20px; height: 20px;.*accent-color: var\(--switch-on\)/.test(rule(".calc-chip input")), "a white check shows on the box in dark mode");
  assert.ok(/min-height: 44px/.test(rule(".calc .calc-switch")));
  assert.ok(/color: var\(--secondary\)/.test(rule(".calc ::placeholder")));
  assert.ok(/\.calc \.presets input:focus-visible \+ label \{ outline: 2px solid var\(--text\); outline-offset: 2px; \}/.test(css), "one focus ring");
  // the rent split's hidden radios stay a pixel, so the page never scrolls sideways
  assert.ok(/width: 1px; height: 1px; min-height: 0; padding: 0; border: 0;/.test(rule(".calc .presets input")));
  assert.ok(/font-family: var\(--serif\); font-weight: 400; font-variant-numeric: tabular-nums;/.test(rule(".calc .figure")));
  // one switch for the site, and it moves only with motion allowed
  assert.equal((css.match(/\n\.switch \{/g) || []).length, 1, "one switch");
  const contrast = css.slice(css.indexOf("@media (prefers-contrast: more)"));
  assert.ok(/\.calc select[^{]*\{ border-color: var\(--secondary\); \}/.test(contrast) && /\.switch \{ background: var\(--secondary\); \}/.test(contrast), "Increase Contrast edges fields and the switch");
});

check("every guide is found: in the sitemap, linked from the guides page, with its own title and description", () => {
  const sitemap = read(join(site, "sitemap.xml"));
  assert.ok(sitemap.includes("entry.noindex != true"), "the sitemap lists every page not marked noindex");
  const hub = read(join(site, "guides.md"));
  const seen = new Set();
  for (const page of [...guides, ...tools]) {
    const text = read(join(site, page));
    const permalink = text.match(/^permalink: (\/[\w-]+)$/m)[1];
    const title = text.match(/^title: "?(.+?)"?$/m)[1];
    const description = text.match(/^description: (.+)$/m)[1];
    assert.ok(!seen.has(title), `${page} repeats a title`);
    seen.add(title);
    assert.ok(description.length >= 70 && description.length <= 160, `${page}'s description is ${description.length} characters`);
    if (page !== "guides.md") assert.ok(hub.includes(`](${permalink})`), `the guides page doesn't link ${permalink}`);
    if (page !== "guides.md") assert.ok(layout.includes(`href="${permalink}"`), `the footer doesn't link ${permalink}`);
    const script = text.match(/^script: \/assets\/([\w-]+)\.js$/m);
    if (tools.includes(page)) assert.ok(/^money: true$/m.test(text), `${page} doesn't load money.js, the shared amount reader`);
    if (tools.includes(page) && page !== "bill-split-calculator.html") {
      assert.ok(script, `${page} names no script`);
      assert.ok(existsSync(join(here, `${script[1]}.mjs`)), `${script[1]}.js has no test in assets/test`);
      assert.ok(read(join(repo, ".github", "workflows", "website.yml")).includes("website/assets/test/*.mjs"), "the Website workflow doesn't run every test");
    }
  }
});

check("the Website workflow runs when a Swift file the tests read changes", () => {
  const workflow = read(join(repo, ".github", "workflows", "website.yml"));
  const files = ["demos.mjs", "motion.mjs"].flatMap((name) =>
    [...read(join(here, name)).matchAll(/join\(repo, ((?:"[^"]+", )*"[^"]+\.swift")\)/g)].map(([, parts]) => JSON.parse(`[${parts}]`).join("/")));
  assert.ok(files.length >= 7, `only ${files.length} Swift files found`);
  for (const file of files) assert.ok(workflow.includes(`- "${file}"`), `${file} isn't in the workflow's paths`);
});

check("prose keeps the rows' focus ring whole, titles uncapped and calculator tables alone", () => {
  const css = read(join(site, "assets", "site.css"));
  const rule = (selector) => {
    const at = css.indexOf(`\n${selector} {`);
    assert.ok(at >= 0, `site.css has no ${selector}`);
    return css.slice(at, css.indexOf("}", at));
  };
  assert.ok(!/overflow/.test(rule(".prose .contents")), "the contents card clips the focus ring");
  assert.match(rule(".prose h1"), /max-width: none/);
  assert.ok(!/\.prose :is\(p, ol, ul\) \+ table/.test(css), "a table inside a calculator takes the guides' margin");
});

check("a page title is one size everywhere, and the home demos start at their headings' edge", () => {
  const css = read(join(site, "assets", "site.css"));
  const rule = (text, selector) => {
    const match = text.match(new RegExp(`(?:^|\\n)${selector.replace(/[.*+?>]/g, "\\$&")} \\{([^}]*)\\}`));
    assert.ok(match, `no rule for ${selector}`);
    return match[1];
  };
  const titles = [rule(css, ".prose h1"), rule(css, ".missing h1"), rule(read(join(site, "b", "balance.css")), ".title"), rule(read(join(repo, "join-site", "join.css")), "h1")];
  for (const title of titles) assert.match(title, /font-size: 34px;|400 34px\//);
  assert.match(rule(css, ".section h2"), /font-size: 28px;/);
  assert.match(rule(css, ".prose h2"), /font-size: 24px;/);
  for (const demo of [".try .stage", ".orbit-frame", ".toggle-row", ".section > .toggle-note", ".payments-stack", ".settle-stage", ".settle-button"]) {
    assert.ok(!/margin[^;]*auto/.test(rule(css, demo)), `${demo} is centered`);
  }
});

// MARK: The orbit, the settle moment and the sample link

check("the orbit draws every payment, before and after Simplify Debts", () => {
  const { orbit } = sample;
  assert.equal(orbit.nodes.length, 6);
  for (const state of ["direct", "simple"]) {
    assert.equal(orbit[state].arcs.length, orbit[state].count, `${state} arcs`);
    assert.equal(orbit[state].rows.length, orbit[state].count, `${state} rows`);
  }
  assert.ok(orbit.simple.count < orbit.direct.count, "simplifying takes payments away");
  const points = (d) => d.split(/[ML]/).length;
  for (const pair of orbit.morph) {
    // a browser can only slide one path into another with the same points
    assert.equal(points(pair.from), points(pair.to));
  }
  assert.ok(orbit.morph.length >= Math.max(orbit.direct.count, orbit.simple.count));
});

check("the middle of the orbit and the settle moment agree with the fewest payments", () => {
  const { orbit, settle } = sample;
  const yours = orbit.simple.rows.filter((row) => row.text.startsWith("You owe "));
  assert.ok(yours.some((row) => row.amount === settle.amount), "settle pays one of your payments");
  assert.equal(settle.headline, `You pay ${settle.receiver.name}`);
  assert.equal(orbit.caption, "You owe");
  // only your own payments are colored: what you owe, and what you're owed
  for (const row of [...orbit.direct.rows, ...orbit.simple.rows]) {
    assert.equal(row.tone, row.text.startsWith("You owe ") ? "owe" : row.text.endsWith(" owes you") ? "owed" : "", row.text);
  }
  assert.equal((read(join(site, "_includes", "orbit-demo.html")).match(/class="figure\{% if row\.tone != "" %\} \{\{ row\.tone \}\}/g) || []).length, 2);
  assert.equal(settle.zero, "$0.00");
});

check("the sample is plain text and numbers, safe to put in a page", () => {
  const walk = (value, path) => {
    if (typeof value === "string") {
      assert.ok(!/[<>"&]/.test(value), `${path} has markup characters`);
    } else if (typeof value === "number") {
      assert.ok(Number.isFinite(value), `${path} is not a number`);
    } else if (value && typeof value === "object") {
      for (const [key, inner] of Object.entries(value)) walk(inner, `${path}.${key}`);
    }
  };
  walk(sample, "sample");
  assert.ok(sample.balanceLink.startsWith("/b/#"), "the sample link opens the balance page");
});

check("the home page shows the orbit, the settle moment and the sample link", () => {
  assert.ok(home.includes("{% include orbit-demo.html %}"));
  assert.ok(home.includes("{% include settle-demo.html %}"));
  assert.ok(home.includes("{{ site.data.sample.balanceLink }}"));
  assert.ok(/^style: \/assets\/orbit\.css$/m.test(home));
  const orbitCSS = read(join(site, "assets", "orbit.css"));
  assert.ok(orbitCSS.includes("site.data.sample.orbit.morph"), "the morph comes from the sample");
  for (const include of ["orbit-demo.html", "settle-demo.html"]) {
    const text = read(join(site, "_includes", include));
    assert.ok(!/<script|style=|on[a-z]+=/i.test(text), `${include} runs nothing and styles nothing inline`);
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
  const names = { paper: "paper", sheet: "sheet", text: "text", secondary: "secondary", tertiary: "tertiary", hairline: "hairline", owed: "owed", owe: "owe", switchOn: "switch-on" };
  for (const [name, css] of Object.entries(names)) {
    const match = ink.match(new RegExp(`static let ${name} = dynamic\\(light: 0x([0-9A-F]{6}), dark: 0x([0-9A-F]{6})\\)`));
    assert.ok(match, `Ink.${name} not found in InkAndType.swift`);
    assert.equal(token(light, css), match[1], `--${css} in light`);
    assert.equal(token(dark, css), match[2], `--${css} in dark`);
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

// MARK: Depth

check("cards, buttons, the strip and the discs are lit as the app lights them", () => {
  const css = read(join(site, "assets", "ink.css"));
  const [light, rest] = css.split("@media (prefers-color-scheme: dark)");
  const [dark, contrast] = rest.split("@media (prefers-contrast: more)");
  const token = (block, name) => {
    const match = block.match(new RegExp(`--${name}: ([^;]+);`));
    assert.ok(match, `--${name} is missing`);
    return match[1];
  };
  const alpha = (value) => String(Number(value)).replace(/^0(?=\.)/, "");
  const card = read(join(repo, "Shared", "Design", "CardSurface.swift"));
  const find = (text, pattern, what) => {
    const match = text.match(pattern);
    assert.ok(match, `${what} not found in the app`);
    return match.slice(1);
  };
  // a SwiftUI shadow's radius is half a CSS blur
  const warm = [...card.matchAll(/\.shadow\(color: Depth\.warmShadow\.opacity\(([\d.]+)\), radius: ([\d.]+), y: ([\d.]+)\)/g)];
  assert.equal(warm.length, 2, "a card has two warm shadows");
  assert.equal(token(light, "shadow"), warm.map(([, a, r, y]) => `0 ${y}px ${r * 2}px rgba(42, 33, 24, ${alpha(a)})`).join(", "));
  const [a, r, y] = find(card, /\.shadow\(color: \.black\.opacity\(([\d.]+)\), radius: ([\d.]+), y: ([\d.]+)\)/, "the dark card shadow");
  assert.equal(token(dark, "shadow"), `0 ${y}px ${r * 2}px rgba(0, 0, 0, ${alpha(a)})`);
  const [below] = find(card, /content\.shadow\(color: \.white\.opacity\(([\d.]+)\), radius: 0, y: 1\)/, "the light letterpress");
  const [above] = find(card, /content\.shadow\(color: \.black\.opacity\(([\d.]+)\), radius: 0, y: -1\)/, "the dark letterpress");
  assert.equal(token(light, "letterpress"), `0 1px 0 rgba(255, 255, 255, ${alpha(below)})`);
  assert.equal(token(dark, "letterpress"), `0 -1px 0 rgba(0, 0, 0, ${alpha(above)})`);
  const [shineDark, shine] = find(card, /\.white\.opacity\(isDark \? ([\d.]+) : ([\d.]+)\), location: 0\)/, "the disc's highlight");
  const [shadeDark, shade] = find(card, /\.black\.opacity\(isDark \? ([\d.]+) : ([\d.]+)\), location: 1\)/, "the disc's shade");
  assert.deepEqual([token(light, "disc-light"), token(light, "disc-dark")], [alpha(shine), alpha(shade)]);
  assert.deepEqual([token(dark, "disc-light"), token(dark, "disc-dark")], [alpha(shineDark), alpha(shadeDark)]);
  const strip = read(join(repo, "Shared", "Design", "ShareStrip.swift"));
  const [cut, cutRadius, cutY] = find(strip, /\.black\.opacity\(showsGroove \? ([\d.]+) : 0\), radius: ([\d.]+), y: ([\d.]+)/, "the strip's groove");
  const [lipDark, lip] = find(strip, /\.white\.opacity\(([\d.]+)\) : \.white\.opacity\(([\d.]+)\)/, "the strip's lower lip");
  const groove = (lit) => `inset 0 ${cutY}px ${cutRadius * 2}px rgba(0, 0, 0, ${alpha(cut)}), 0 1px 0 rgba(255, 255, 255, ${alpha(lit)})`;
  assert.deepEqual([token(light, "groove"), token(dark, "groove")], [groove(lip), groove(lipDark)]);
  const button = read(join(repo, "Splt", "DesignSystem", "Ink.swift"));
  const [topDark, topPressed, top] = find(button, /topLight\(strength: isDark \? ([\d.]+) : \(isPressed \? ([\d.]+) : ([\d.]+)\)\)/, "the button's lit edge");
  const [castDark, cast] = find(button, /Color\.black\.opacity\(([\d.]+)\) : Depth\.warmShadow\.opacity\(([\d.]+)\)/, "the button's shadow");
  const [pressedRadius, radius, pressedY, restY] = find(button, /radius: isPressed \? (\d+) : (\d+),\s+y: isPressed \? (\d+) : (\d+)/, "the button's shadow size");
  const slab = (lit, y, r, color) => `inset 0 1px 0 rgba(255, 255, 255, ${alpha(lit)}), 0 ${y}px ${r * 2}px rgba(${color})`;
  assert.equal(token(light, "button"), slab(top, restY, radius, `42, 33, 24, ${alpha(cast)}`));
  assert.equal(token(light, "button-pressed"), slab(topPressed, pressedY, pressedRadius, `42, 33, 24, ${alpha(cast)}`));
  assert.equal(token(dark, "button"), slab(topDark, restY, radius, `0, 0, 0, ${alpha(castDark)}`));
  assert.equal(token(dark, "button-pressed"), slab(topDark, pressedY, pressedRadius, `0, 0, 0, ${alpha(castDark)}`));
  for (const name of ["letterpress", "groove", "button", "button-pressed"]) assert.equal(token(contrast, name), "none", `--${name} with Increase Contrast`);
  assert.equal(token(contrast, "shadow"), "0 0 0 1.5px var(--tertiary)");
  // and no page lights anything by hand
  for (const file of ["assets/site.css", "b/balance.css"]) {
    const text = read(join(site, ...file.split("/")));
    assert.ok(!/text-shadow: (?!var\(--letterpress\))/.test(text), `${file} has its own letterpress`);
    assert.ok(!/inset 0 1px [^;]*rgba/.test(text), `${file} has its own lit edge`);
  }
});

// MARK: Motion

const ink = read(join(site, "assets", "ink.css"));
const generated = ink.slice(ink.indexOf(motion.BEGIN), ink.indexOf(motion.END) + motion.END.length);
const styles = {
  "assets/ink.css": ink.replace(generated, ""),
  "assets/site.css": read(join(site, "assets", "site.css")),
  "assets/orbit.css": read(join(site, "assets", "orbit.css")),
  "b/balance.css": read(join(site, "b", "balance.css")),
};

// Each declaration with the at-rules around it. Liquid and front matter are taken out first.
function declarations(css) {
  const text = css
    .replace(/^---[\s\S]*?---/, "")
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/\{%-?[\s\S]*?-?%\}/g, "")
    .replace(/\{\{[\s\S]*?\}\}/g, "0");
  const found = [];
  const stack = [];
  let buffer = "";
  const flush = () => {
    const match = buffer.match(/^\s*([\w-]+)\s*:([\s\S]*)$/);
    if (match && stack.length) found.push({ property: match[1], value: match[2].trim(), within: stack.filter((p) => p.startsWith("@")) });
    buffer = "";
  };
  for (const character of text) {
    if (character === "{") {
      stack.push(buffer.trim());
      buffer = "";
    } else if (character === ";") {
      flush();
    } else if (character === "}") {
      flush();
      stack.pop();
    } else {
      buffer += character;
    }
  }
  return found;
}
const allDeclarations = Object.entries(styles).flatMap(([file, css]) => declarations(css).map((entry) => ({ file, ...entry })));
const moving = allDeclarations.filter(({ property }) => /^(transition|animation)(-|$)/.test(property));
const sheet = (file) => styles[file].replace(/\/\*[\s\S]*?\*\//g, "");

check("the motion tokens in ink.css are exactly what motion.mjs writes from the app's Swift", () => {
  const swift = read(motion.paths.motion);
  const tokens = motion.readMotion(swift);
  assert.deepEqual(Object.keys(tokens), ["smooth", "snappy", "quick", "settle", "reveal"]);
  assert.equal([...swift.matchAll(/static let \w+ = Animation\b/g)].length, 5, "every Animation in Motion is read");
  assert.ok(generated.startsWith(motion.BEGIN), "ink.css has the generated block");
  assert.equal(generated, motion.block(), "run node website/assets/test/motion.mjs --write");
});

check("each token follows the app's spring, in linear() and in the fallback", () => {
  const [plain, modern] = generated.split("@supports");
  for (const [name, spring] of Object.entries(motion.readMotion())) {
    const time = motion.settlingTime(spring);
    const linear = modern.match(new RegExp(`--motion-${name}: ([\\d.]+)s linear\\(([^)]*)\\);`));
    assert.ok(linear, `--motion-${name} has a linear() curve`);
    assert.equal(Number(linear[1]), time, `--motion-${name} lasts until the spring settles`);
    assert.ok(time > spring.duration && time < spring.duration * 1.6, `--motion-${name} is near its duration`);
    const parts = linear[2].split(",").map((part) => part.trim().split(/\s+/).map(parseFloat));
    assert.ok(parts.length >= 12 && parts.length <= 40, `--motion-${name} has ${parts.length} stops`);
    const stops = parts.map(([value, at], index) => [value, at ?? (index === 0 ? 0 : 100)]);
    const curve = (x) => {
      const index = stops.findIndex(([, at]) => at / 100 >= x);
      if (index <= 0) return stops[0][0];
      const [[v0, a0], [v1, a1]] = [stops[index - 1], stops[index]];
      return v0 + ((x * 100 - a0) / (a1 - a0)) * (v1 - v0);
    };
    const bezier = plain.match(new RegExp(`--motion-${name}: ([\\d.]+)s cubic-bezier\\(([^)]*)\\);`));
    assert.ok(bezier, `--motion-${name} has a cubic-bezier() fallback`);
    assert.equal(Number(bezier[1]), time);
    const points = bezier[2].split(",").map(Number);
    for (let step = 0; step <= 200; step += 1) {
      const x = step / 200;
      const truth = motion.springAt(spring, x * time);
      assert.ok(Math.abs(curve(x) - truth) < 0.004, `--motion-${name} strays from the spring at ${x}`);
      assert.ok(Math.abs(motion.bezierAt(points, x) - truth) < 0.05, `--motion-${name}'s fallback strays at ${x}`);
    }
    if (spring.bounce === 0) assert.ok(stops.every(([value]) => value <= 1), `--motion-${name} overshoots without a bounce`);
  }
});

check("the settle demo plays SettleCeremony's steps, at its times", () => {
  const { steps, fade } = motion.readCeremony();
  assert.deepEqual(steps.map((step) => [step.change, step.at]), [["contraction", 0], ["ring", 0.28], ["rolled", 0.44], ["finished", 1]]);
  assert.deepEqual(steps.map((step) => step.ease ?? step.token ?? "spring"), ["easeIn", "easeOut", "spring", "settle"]);
  assert.deepEqual([fade.ease, fade.duration], ["easeInOut", 0.3]);
  const css = sheet("assets/site.css");
  // some rule for the selector plays the step's curve from the step's start
  const uses = (selector, token) => {
    const bodies = css.split(`${selector} {`).slice(1).map((rest) => rest.slice(0, rest.indexOf("}")));
    assert.ok(bodies.length, `${selector} not found`);
    assert.ok(bodies.some((body) => body.includes(`var(${token}) var(${token}-at)`)), `${selector} plays ${token}`);
  };
  uses(".settle-demo:has(#settle-play:checked) .stage :is(.contract, .track, .paid, .dot, .knob)", "--ceremony-contract");
  uses(".settle-demo:has(#settle-play:checked) .stage .closing-ring", "--ceremony-ring");
  uses(".settle-demo:has(#settle-play:checked) .settle-amount span", "--ceremony-roll");
  uses(".settle-demo:has(#settle-play:checked) .headline", "--ceremony-finish");
  uses(".settle-demo:has(#settle-play:checked) .note span", "--ceremony-finish");
});

check("at rest the settle line ends at the knob", () => {
  // the dash is a share of the path. A non-scaling stroke would measure it in screen pixels instead, so
  // the line would stop short of the knob or run past it, by more the wider the page
  const rules = [...sheet("assets/site.css").matchAll(/([^{}]*)\{([^{}]*)\}/g)];
  const lines = rules.filter(([, selector]) => /\.(track|paid)\b/.test(selector));
  assert.ok(lines.length >= 3);
  for (const [, selector, body] of lines) {
    if (body.includes("vector-effect")) assert.ok(/stroke-dasharray: none/.test(body) && selector.includes("#settle-play:checked"), `${selector.trim()} holds its stroke while it is dashed`);
  }
  const include = read(join(site, "_includes", "settle-demo.html"));
  assert.equal((include.match(/pathLength="1" stroke-dasharray="\{\{ s\.knobT \}\} 1"/g) || []).length, 2, "both lines are drawn up to the knob");
  assert.ok(!include.includes("vector-effect"));
});

check("each demo moves with the token for its job, as in the app", () => {
  const jobs = [
    // things under your finger: SplitBarView settles with snappy, its handle and label with quick
    ["assets/site.css", /\.splitbar\.live \.seg \{ transition: width var\(--motion-snappy\)/],
    ["assets/site.css", /\.splitbar\.live \.handle \{ transition: translate var\(--motion-snappy\), scale var\(--motion-quick\)/],
    ["assets/site.css", /\.splitbar\.live \.callout \{ transition: opacity var\(--motion-quick\)/],
    // presses and toggles: PrimaryButtonStyle and the Simplify Debts switch
    ["assets/site.css", /\.primary \{ transition: translate var\(--motion-quick\), scale var\(--motion-quick\)/],
    ["b/balance.css", /\.primary \{ transition: translate var\(--motion-quick\), scale var\(--motion-quick\)/],
    ["assets/site.css", /\.switch::after \{ transition: translate var\(--motion-quick\)/],
    // a layout change: the list under the orbit
    ["assets/site.css", /\.fold \{ transition: grid-template-rows var\(--motion-smooth\)/],
    // a slow reveal: the orbit's morph, as BalanceOrbitView plays it
    ["assets/orbit.css", /\.orbit \.morph \.arc \{ transition: d var\(--motion-reveal\), fill var\(--motion-reveal\)/],
  ];
  for (const [file, pattern] of jobs) assert.ok(pattern.test(sheet(file)), `${file} has ${pattern}`);
  const defined = new Set([...ink.matchAll(/(--(?:motion|ceremony)-[\w-]+):/g)].map((match) => match[1]));
  for (const [file, css] of Object.entries(styles)) {
    for (const [, name] of css.matchAll(/var\((--(?:motion|ceremony)-[\w-]+)\)/g)) assert.ok(defined.has(name), `${file} uses ${name}, which ink.css doesn't define`);
  }
});

check("no curve or duration is copied by hand outside the tokens", () => {
  // the reel drifts at an even pace; it is the one motion that isn't the app's
  const allowed = new Set(["--reel-drift: 56s linear"]);
  for (const { file, property, value } of allDeclarations) {
    if (allowed.has(`${property}: ${value}`)) continue;
    const where = `${file}: ${property}: ${value}`;
    assert.ok(!/cubic-bezier\(|linear\(|steps\(|\b(ease|ease-in|ease-out|ease-in-out|linear(?!-gradient)|step-start|step-end)\b/.test(value), `a hand-written curve in ${where}`);
    assert.ok(!/(^|[\s,(])(\d*\.\d+|[1-9]\d*)m?s\b/.test(value), `a hand-written duration in ${where}`);
  }
  for (const page of ["index.html", "404.html", "b/index.html", "bill-split-calculator.html", "_layouts/default.html", "_includes/orbit-demo.html", "_includes/settle-demo.html", "_includes/get.html"]) {
    const html = read(join(site, page));
    assert.ok(!/<style|style="[^"]*(transition|animation)/i.test(html), `${page} styles motion inline`);
    for (const banned of [".animate(", "requestAnimationFrame", "setInterval", "style.transition", "style.animation", "behavior: \"smooth\""]) {
      assert.ok(!html.includes(banned), `${page} animates from script with ${banned}`);
    }
  }
  for (const banned of [".animate(", "requestAnimationFrame", "setTimeout", "setInterval", "style.transition", "style.animation", "behavior: \"smooth\""]) {
    assert.ok(!script.includes(banned), `split-demo.js animates from script with ${banned}`);
    assert.ok(!calculatorScript.includes(banned), `calculator.js animates from script with ${banned}`);
  }
  assert.ok(!allDeclarations.some(({ property, value }) => property === "scroll-behavior" && value === "smooth"), "no smooth scrolling");
});

check("everything moves only with motion allowed; Reduce Motion gets the app's quiet fades", () => {
  assert.ok(moving.length > 10);
  for (const { file, property, value, within } of moving) {
    const where = `${file}: ${property}: ${value}`;
    if (within.some((rule) => /prefers-reduced-motion:\s*no-preference/.test(rule))) continue;
    assert.ok(within.some((rule) => /prefers-reduced-motion:\s*reduce/.test(rule)), `${where} moves even with Reduce Motion on`);
    // with Reduce Motion on, only the settle moment's one cross fade, of opacity and color
    assert.ok(/^(opacity|color|visibility) var\(--ceremony-fade\)(, (opacity|color|visibility) var\(--ceremony-fade\))*$/.test(value), `${where} isn't a quiet fade`);
  }
});

if (failures > 0) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
