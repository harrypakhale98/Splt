// Checks the rent split calculator: its arithmetic, its page and what its script may do.
//
//   node website/assets/test/rent-split.mjs
//
// The shares must add up to the rent exactly for every method, a bigger room or income must never pay
// less, and the page's numbers must be the ones in the roommates guide. Needs Node 18.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const site = join(here, "..", "..");
const read = (path) => readFileSync(path, "utf8");

const script = read(join(site, "assets", "rent-split.js"));
const css = read(join(site, "assets", "rent-split.css"));
const page = read(join(site, "rent-split-calculator.html"));
const guide = read(join(site, "split-rent-with-roommates.md"));

// the script hands its arithmetic to `module` when there is no page, so it can be checked here
const sandbox = { module: { exports: {} }, Math, Number, Array, String, BigInt };
// the calculator reads amounts with money.js, which the page loads first
vm.runInNewContext(readFileSync(new URL("../money.js", import.meta.url), "utf8"), sandbox);
vm.runInNewContext(script, sandbox);
const rent = sandbox.module.exports;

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
const sum = (values) => values.reduce((total, value) => total + value, 0);

// A seeded random number generator (mulberry32), so a failure can be run again
function random(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const next = random(20261208);
const between = (low, high) => low + Math.floor(next() * (high - low + 1));
const amount = () => [between(0, 9), between(0, 99999), between(0, 999999), between(0, 99999999999)][between(0, 3)];
function household(withExtras) {
  const count = between(rent.MIN_PEOPLE, rent.MAX_PEOPLE);
  return Array.from({ length: count }, () => ({
    size: [between(1, 100), between(5000, 50000), between(1, 99999999999)][between(0, 2)],
    income: between(0, 3) === 0 ? 0 : amount(),
    extra: withExtras && between(0, 2) === 0 ? between(0, 20000) : 0,
  }));
}
const example = (sizes, incomes = [0, 0, 0]) => sizes.map((size, index) => ({ size, income: incomes[index], extra: 0 }));

// MARK: The arithmetic

check("every method adds up to the rent exactly (20,000 seeded households)", () => {
  for (let round = 0; round < 5000; round += 1) {
    const total = amount();
    const people = household(round % 2 === 1);
    for (const method of rent.METHODS) {
      const result = rent.calculate(total, method, people);
      if (result.error) {
        assert.ok(["income", "extra"].includes(result.error), `${method}: unexpected ${result.error}`);
        continue;
      }
      assert.equal(result.shares.length, people.length);
      assert.equal(sum(result.shares), total, `${method} on ${total}`);
      assert.equal(sum(result.base), total);
      assert.ok(result.shares.every((share) => Number.isSafeInteger(share) && share >= 0), `${method}: a share isn't whole money`);
    }
  }
});

check("a bigger room never pays less, and nor does a bigger income", () => {
  for (let round = 0; round < 5000; round += 1) {
    const total = amount();
    const people = household(false);
    for (const [method, key] of [["size", "size"], ["half", "size"], ["income", "income"], ["equal", null]]) {
      const result = rent.calculate(total, method, people);
      if (result.error) continue;
      for (let a = 0; a < people.length; a += 1) {
        for (let b = 0; b < people.length; b += 1) {
          if (key && people[a][key] > people[b][key]) {
            assert.ok(result.shares[a] >= result.shares[b], `${method}: ${people[a][key]} pays ${result.shares[a]}, ${people[b][key]} pays ${result.shares[b]}`);
          }
        }
      }
      if (!key) assert.ok(Math.max(...result.shares) - Math.min(...result.shares) <= 1, "equal shares are a cent apart at most");
    }
  }
});

check("the leftover cents go to the largest remainders, ties to the earlier person", () => {
  assert.deepEqual(plain(rent.allocate(100, [1, 1, 1])), [34, 33, 33]);
  assert.deepEqual(plain(rent.allocate(100, [1, 1, 2])), [25, 25, 50]);
  assert.deepEqual(plain(rent.allocate(10, [1, 2])), [3, 7]);
  assert.deepEqual(plain(rent.allocate(1, [1, 1])), [1, 0]);
  assert.deepEqual(plain(rent.allocate(0, [3, 4])), [0, 0]);
  assert.equal(rent.allocate(5, [0, 0]), null);
  // large weights stay exact: these products are far past 2^53
  const big = rent.allocate(99999999999, [99999999999, 99999999998, 1]);
  assert.equal(sum(big), 99999999999);
  assert.deepEqual(plain(big), [50000000000, 49999999999, 0]);
});

check("an extra is added to that person and taken off the others in proportion", () => {
  for (let round = 0; round < 2000; round += 1) {
    const total = amount();
    const people = household(false);
    const payer = between(0, people.length - 1);
    const extra = between(1, 50000);
    people[payer].extra = extra;
    const result = rent.calculate(total, "size", people);
    if (result.error) {
      // only when the others pay less than the extra in all
      assert.equal(result.error, "extra");
      const base = rent.calculate(total, "size", people.map((person) => ({ ...person, extra: 0 }))).shares;
      assert.ok(extra > total - base[payer], `${extra} could have come off ${total - base[payer]}`);
      continue;
    }
    assert.equal(result.shares[payer], result.base[payer] + extra);
    result.shares.forEach((share, index) => { if (index !== payer) assert.ok(share <= result.base[index]); });
    assert.equal(sum(result.shares), total);
  }
  // the page's example: $60 for Alex's parking, by room size
  const people = example([15000, 12000, 9000]);
  people[0].extra = 6000;
  assert.deepEqual(plain(rent.calculate(240000, "size", people).shares), [106000, 76571, 57429]);
  assert.ok(page.includes("Alex pays $1,060, Sam pays $765.71 and Riley pays $574.29"));
  // more than the others pay can't be taken off them
  const greedy = example([15000, 12000, 9000]);
  greedy[0].extra = 140001;
  assert.equal(rent.calculate(240000, "size", greedy).error, "extra");
});

check("the guide's $2,400 flat comes out the same here", () => {
  const rooms = example([15000, 12000, 9000], [600000, 400000, 200000]);
  const cases = [["equal", [80000, 80000, 80000]], ["size", [100000, 80000, 60000]], ["half", [90000, 80000, 70000]], ["income", [120000, 80000, 40000]]];
  for (const [method, shares] of cases) assert.deepEqual(plain(rent.calculate(240000, method, rooms).shares), shares, method);
  // the same sizes typed as people type them
  assert.deepEqual(["150", "120", "90"].map(rent.parseSize), [15000, 12000, 9000]);
  assert.deepEqual([100000, 80000, 60000].map((share, index) => rent.rate(share, rooms[index].size)), [667, 667, 667]);
  // and the guide says so too
  for (const text of ["150, 120 and 90 square feet", "$1,000", "$800", "$600", "**$900**, **$800** and **$700**", "$6,000", "$4,000", "$2,000", "$1,200, and they pay $800 and $400"]) {
    assert.ok(guide.includes(text), `the guide says "${text}"`);
  }
});

check("amounts, sizes and incomes are read in minor units, as people type them", () => {
  const cases = [["2400", 2, 240000], ["2,400", 2, 240000], ["2.400,50", 2, 240050], ["$2,400.5", 2, 240050], ["1,000", 0, 1000], ["", 2, null], ["abc", 2, null], ["1234567890", 2, null]];
  for (const [text, digits, minor] of cases) assert.equal(rent.parseMinor(text, digits), minor, `"${text}"`);
  assert.equal(rent.parseOptional("", 2), 0);
  assert.equal(rent.parseOptional("  ", 2), 0);
  assert.equal(rent.parseOptional("60", 2), 6000);
  assert.equal(rent.parseOptional("x", 2), null);
  for (const [text, size] of [["150", 15000], ["12.5", 1250], ["12,5", 1250], ["1,200", 120000], ["0", 0]]) assert.equal(rent.parseSize(text), size, `"${text}"`);
});

check("a household that can't be split says why", () => {
  const rooms = example([15000, 12000, 9000], [0, 0, 0]);
  assert.equal(rent.calculate(240000, "size", rooms.slice(0, 1)).error, "people");
  assert.equal(rent.calculate(240000, "size", Array.from({ length: 11 }, () => rooms[0])).error, "people");
  assert.equal(rent.calculate(240000, "size", [...rooms.slice(0, 2), { size: 0, income: 0, extra: 0 }]).error, "size");
  assert.equal(rent.calculate(240000, "half", [...rooms.slice(0, 2), { size: null, income: 0, extra: 0 }]).error, "size");
  assert.equal(rent.calculate(240000, "income", rooms).error, "income");
  assert.equal(rent.calculate(-1, "equal", rooms).error, "rent");
  assert.equal(rent.calculate(240000, "equal", rooms).error, undefined);
});

// MARK: The page

check("the page names its script and style, with the right front matter", () => {
  const front = page.match(/^---\n([\s\S]*?)\n---/)[1];
  assert.ok(/^script: \/assets\/rent-split\.js$/m.test(front));
  assert.ok(/^style: \/assets\/rent-split\.css$/m.test(front));
  assert.ok(/^permalink: \/rent-split-calculator$/m.test(front));
  assert.ok(/^title: Rent Split Calculator by Room Size and Income$/m.test(front));
  assert.ok(/^guide: true$/m.test(front) && /^published: 2026-12-08$/m.test(front) && /^updated: 2026-12-08$/m.test(front));
  const description = front.match(/^description: (.+)$/m)[1];
  assert.ok(description.length >= 70 && description.length <= 155, `the description is ${description.length} characters`);
});

check("the page shows the answer before the script runs, and works without it", () => {
  assert.ok(/<form class="calc card rent" data-rent hidden>/.test(page), "the form waits for the script");
  assert.ok(page.includes("<noscript>"));
  assert.ok(page.includes('value="2400"') && page.includes('value="150"') && page.includes('value="120"') && page.includes('value="90"'));
  assert.ok(page.includes('value="6000"') && page.includes('value="4000"') && page.includes('value="2000"'));
  assert.ok(/id="method-size" value="size" checked/.test(page), "by room size is chosen");
  const cells = [...page.matchAll(/<tr><th scope="row">(\w+)<\/th><td class="figure">([^<]+)<\/td><td>([^<]+)<\/td><td class="figure">([^<]+)<\/td><\/tr>/g)].map((match) => match.slice(1));
  assert.deepEqual(cells, [["Alex", "$1,000", "41.7%", "$6.67"], ["Sam", "$800", "33.3%", "$6.67"], ["Riley", "$600", "25%", "$6.67"]]);
  assert.ok(page.includes("$1,000 + $800 + $600 = $2,400, so it adds up exactly."));
  assert.ok(/<p class="calc-detail" data-out="detail" aria-live="polite" aria-atomic="true">/.test(page), "the summary line is announced");
  assert.equal((page.match(/aria-live/g) || []).length, 1, "only the summary line is live");
});

check("every field has a label and every button a name", () => {
  const form = page.match(/<form[\s\S]*?<\/form>/)[0];
  const inputs = [...form.matchAll(/<input [^>]*>/g)].map((match) => match[0]);
  const radios = inputs.filter((input) => input.includes('type="radio"'));
  assert.equal(radios.length, 4);
  for (const radio of radios) assert.ok(form.includes(`<label for="${radio.match(/id="([\w-]+)"/)[1]}">`));
  const wrapped = [...form.matchAll(/<label[^>]*><span[^>]*>[^<]+<\/span><(input|select) /g)].length;
  assert.equal(wrapped, inputs.length - radios.length + 2, "each field sits in its label");
  for (const [button] of form.matchAll(/<button [^>]*>[\s\S]*?<\/button>/g)) {
    assert.ok(/^<button type="button"[^>]*>(Add Roommate|Remove<span class="hidden"> \w+<\/span>)<\/button>$/.test(button), `${button} isn't Add or a named Remove`);
  }
  assert.ok(/<fieldset[^>]*>\s*<legend/.test(form));
});

check("the page reads as a guide and links to the app and the full guide", () => {
  const body = page.replace(/^---[\s\S]*?---/, "").replace(/<form[\s\S]*?<\/form>/, "").replace(/<[^>]+>/g, " ").replace(/\{%[^%]*%\}/g, " ");
  const words = body.split(/\s+/).filter(Boolean).length;
  assert.ok(words >= 350, `${words} words`);
  assert.ok(page.includes("{% include get.html %}"));
  for (const link of ['href="/"', 'href="/split-rent-with-roommates"', 'href="/split-expenses-as-a-couple"', 'href="/bill-split-calculator"']) {
    assert.ok(page.includes(link), `links ${link}`);
  }
  assert.ok(/<h2 id="more-guides">More guides<\/h2>/.test(page));
  assert.ok(/<h1>[^<]+<\/h1>/.test(page) && (page.match(/<h1>/g) || []).length === 1);
});

// MARK: What the script and style may do

check("the script never writes HTML, stores anything, talks to the network or animates", () => {
  for (const banned of [
    "innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(", "new Function",
    "localStorage", "sessionStorage", "indexedDB", "document.cookie", "fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket",
    ".animate(", "requestAnimationFrame", "setTimeout", "setInterval", "style.transition", "style.animation", "behavior: \"smooth\"", "scrollIntoView",
    "http:", "https:", "import(", "require(",
  ]) {
    assert.ok(!script.includes(banned), `rent-split.js uses ${banned}`);
  }
  assert.ok(!/<script|style=|on[a-z]+=/i.test(page.replace(/^---[\s\S]*?---/, "")), "the page runs and styles nothing inline");
});

check("the style uses only ink.css colors, moves nothing, and leaves the controls to site.css", () => {
  const rules = css.replace(/\/\*[\s\S]*?\*\//g, "");
  assert.ok(!/#[0-9a-f]{3,8}\b|rgba?\(|hsla?\(|\b(white|black|Canvas|CanvasText)\b/i.test(rules), "a raw color");
  assert.ok(!/transition|animation|scroll-behavior|@keyframes/.test(rules), "something moves");
  for (const [, name] of rules.matchAll(/var\((--[\w-]+)\)/g)) {
    assert.ok(read(join(site, "assets", "ink.css")).includes(`${name}:`) || read(join(site, "assets", "site.css")).includes(`${name}:`), `${name} isn't a token`);
  }
  // buttons, the method's choices, focus and placeholders are the calculators' shared controls in site.css
  assert.ok(!/button|focus|placeholder|presets|min-height|border-radius/.test(rules), "rent-split.css styles a control of its own");
});

check("the table is set tighter on a small phone, so its last column isn't cut", () => {
  const small = css.match(/@media \(max-width: 374px\) \{([\s\S]*?)\n\}/)[1];
  assert.match(small, /\.sums :is\(th, td\)[^{]*\{ padding-right: 6px; \}/);
  assert.match(small, /\.sums tbody :is\(th, td\) \{ font-size: 13px;/);
});

if (failures > 0) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
