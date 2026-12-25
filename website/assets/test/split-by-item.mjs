// Checks the split by item calculator: its arithmetic, the numbers on its page and what its script may do.
//
//   node website/assets/test/split-by-item.mjs
//
// The script in website/assets/split-by-item.js hands its arithmetic to `module` when there is no page, so
// it runs here in a sandbox. Every split has to add up to the bill to the cent, over thousands of seeded
// random bills, and the numbers written into split-bill-by-item.html, both the calculator's first answer
// and the worked example, have to be the ones the script works out. Needs Node 18.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const site = join(here, "..", "..");
const read = (path) => readFileSync(path, "utf8");

const script = read(join(site, "assets", "split-by-item.js"));
const css = read(join(site, "assets", "split-by-item.css"));
const page = read(join(site, "split-bill-by-item.html"));

const sandbox = { module: { exports: {} } };
// the calculator reads amounts with money.js, which the page loads first
vm.runInNewContext(readFileSync(new URL("../money.js", import.meta.url), "utf8"), sandbox);
vm.runInNewContext(script, sandbox);
const calc = sandbox.module.exports;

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
const sum = (values) => values.reduce((a, b) => a + b, 0);
const usd = (minor) => `$${Math.floor(minor / 100).toLocaleString("en-US")}.${String(minor % 100).padStart(2, "0")}`;
const unescape = (text) => text.replace(/&#39;/g, "'").replace(/&amp;/g, "&");

// A small seeded generator, so every run checks the same bills
function generator(seed) {
  let state = seed >>> 0;
  const next = () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const int = (low, high) => low + Math.floor(next() * (high - low + 1));
  return { next, int };
}

// The worked example: a shared starter and a main each, $5.49 tax and an 18% tip before tax
const dinner = {
  people: 3,
  items: [{ price: 1350, who: [0, 1, 2] }, { price: 1600, who: [0] }, { price: 1950, who: [1] }, { price: 1200, who: [2] }],
  tax: 549,
  tipPoints: 1800,
};

// MARK: The arithmetic

check("the allocator adds up and rounds as the app's LargestRemainderAllocator does", () => {
  assert.deepEqual(plain(calc.allocate(100, [1, 1, 1])), [34, 33, 33]);
  assert.deepEqual(plain(calc.allocate(100, [1, 1, 1], 1)), [33, 34, 33]);
  assert.deepEqual(plain(calc.allocate(101, [1, 1, 1], 2)), [34, 33, 34]);
  assert.deepEqual(plain(calc.allocate(1001, [3333, 3333, 3334])), [334, 333, 334]);
  assert.deepEqual(plain(calc.allocate(549, [2050, 2400, 1650])), [185, 216, 148], "a tie goes to the earlier person");
  assert.deepEqual(plain(calc.allocate(5, [0, 0])), [0, 0]);
  assert.deepEqual(plain(calc.allocate(7, [0, 3, 0])), [0, 7, 0]);
  // past 2^53 in the products, still exact
  assert.deepEqual(plain(calc.allocate(99999999999, [99999999999, 1])), [99999999998, 1]);
});

check("tax and tip percents round half up to the cent", () => {
  assert.equal(calc.percentOf(6100, 1800), 1098);
  assert.equal(calc.percentOf(6649, 1800), 1197);
  assert.equal(calc.percentOf(50, 1000), 5);
  assert.equal(calc.percentOf(25, 1000), 3);
  assert.equal(calc.percentOf(0, 2000), 0);
  assert.equal(calc.percentOf(99999999999, 10000), 99999999999);
});

check("it reads amounts and percents as people type them", () => {
  const cases = [["13.50", 2, 1350], ["1,234.56", 2, 123456], ["1.234,56", 2, 123456], ["12,5", 2, 1250],
    ["$40", 2, 4000], ["1,000", 2, 100000], ["1,000", 0, 1000], [".5", 2, 50], ["", 2, null], ["abc", 2, null], ["1234567890", 2, null]];
  for (const [text, digits, minor] of cases) assert.equal(calc.parseMinor(text, digits), minor, `"${text}"`);
  for (const [text, points] of [["18", 1800], ["8.875", null], ["8.87", 887], ["12,5", 1250], ["20%", 2000], ["", 0], ["100", 10000], ["101", null], ["x", null]]) {
    assert.equal(calc.parsePercent(text), points, `"${text}"`);
  }
});

check("everyone's totals add up to the bill exactly, over 5,000 random bills", () => {
  const random = generator(20261208);
  for (let round = 0; round < 5000; round += 1) {
    const people = random.int(calc.MIN_PEOPLE, calc.MAX_PEOPLE);
    const count = random.int(1, 30);
    const scale = [100, 10000, 1000000, 100000000000][random.int(0, 3)];
    const items = Array.from({ length: count }, () => {
      const who = Array.from({ length: people }, (_, index) => index).filter(() => random.next() < 0.4);
      if (who.length === 0) who.push(random.int(0, people - 1));
      return { price: random.next() < 0.05 ? 0 : random.int(0, scale), who };
    });
    const percentTax = random.next() < 0.5;
    const input = {
      people,
      items,
      tax: percentTax ? 0 : random.int(0, scale),
      taxPoints: percentTax ? random.int(0, 2500) : null,
      tipPoints: [0, 1000, 1500, 1800, 2000, 2250, random.int(0, 10000)][random.int(0, 6)],
      tipOnTax: random.next() < 0.5,
    };
    const result = calc.calculate(input);
    const where = `round ${round}`;
    const subtotal = sum(items.map((item) => item.price));
    assert.equal(result.subtotal, subtotal, where);
    if (percentTax) assert.equal(result.tax, calc.percentOf(subtotal, input.taxPoints), where);
    else assert.equal(result.tax, input.tax, where);
    assert.equal(result.tip, calc.percentOf(input.tipOnTax ? subtotal + result.tax : subtotal, input.tipPoints), where);
    assert.equal(result.total, subtotal + result.tax + result.tip, where);
    assert.equal(sum(result.items), result.subtotal, `${where}: items`);
    assert.equal(sum(result.taxes), result.tax, `${where}: tax`);
    assert.equal(sum(result.tips), result.tip, `${where}: tip`);
    assert.equal(sum(result.totals), result.total, `${where}: totals`);
    for (const list of [result.items, result.taxes, result.tips, result.totals]) {
      assert.equal(list.length, people);
      assert.ok(list.every((value) => Number.isSafeInteger(value) && value >= 0), `${where}: whole, not negative`);
    }
    for (let person = 0; person < people; person += 1) {
      assert.equal(result.totals[person], result.items[person] + result.taxes[person] + result.tips[person]);
      // each item is within a unit of an even share, so a person's items are within a unit per item
      const exact = items.reduce((total, item) => total + (item.who.includes(person) ? item.price / item.who.length : 0), 0);
      const mine = items.filter((item) => item.who.includes(person)).length;
      assert.ok(Math.abs(result.items[person] - exact) <= mine + 1e-6 * exact, `${where}: person ${person}'s items`);
      if (subtotal > 0) {
        // tax and tip within a unit of the exact proportional share
        for (const [shares, whole] of [[result.taxes, result.tax], [result.tips, result.tip]]) {
          const product = BigInt(whole) * BigInt(result.items[person]);
          const share = BigInt(shares[person]) * BigInt(subtotal);
          const gap = share > product ? share - product : product - share;
          assert.ok(gap < BigInt(subtotal), `${where}: person ${person}'s share isn't in proportion`);
        }
        if (result.items[person] === 0) assert.equal(result.totals[person], 0, `${where}: nothing ordered, nothing paid`);
      }
    }
  }
});

check("shared items split evenly, with the odd cent taking turns", () => {
  const result = calc.calculate({ people: 3, items: [{ price: 100, who: [0, 1, 2] }, { price: 100, who: [0, 1, 2] }, { price: 100, who: [0, 1, 2] }] });
  assert.deepEqual(plain(result.items), [100, 100, 100]);
  const two = calc.calculate({ people: 2, items: [{ price: 1, who: [0, 1] }, { price: 1, who: [0, 1] }] });
  assert.deepEqual(plain(two.items), [1, 1]);
});

check("with nothing priced, tax and tip are shared equally by the people who had something", () => {
  const result = calc.calculate({ people: 3, items: [{ price: 0, who: [0, 2] }], tax: 101 });
  assert.deepEqual(plain(result.taxes), [51, 0, 50]);
  assert.equal(sum(result.totals), 101);
  assert.throws(() => calc.calculate({ people: 2, items: [{ price: 100, who: [] }] }));
});

check("the worked example: Maya $26.04, Sam $30.48, Leo $20.95", () => {
  const result = calc.calculate(dinner);
  assert.deepEqual(plain(result), {
    subtotal: 6100, tax: 549, tip: 1098, total: 7747,
    items: [2050, 2400, 1650], taxes: [185, 216, 148], tips: [369, 432, 297], totals: [2604, 3048, 2095],
  });
  const rows = [...page.matchAll(/<tr><td>(\w+)<\/td><td class="figure">(\$[\d.,]+)<\/td><td class="figure">(\$[\d.,]+)<\/td><td class="figure">(\$[\d.,]+)<\/td><td class="figure">(\$[\d.,]+)<\/td><\/tr>/g)];
  assert.deepEqual(rows.map((row) => row.slice(1)), [
    ["Maya", ...[0, 0, 0, 0].map((_, at) => usd([result.items, result.taxes, result.tips, result.totals][at][0]))],
    ["Sam", ...[0, 0, 0, 0].map((_, at) => usd([result.items, result.taxes, result.tips, result.totals][at][1]))],
    ["Leo", ...[0, 0, 0, 0].map((_, at) => usd([result.items, result.taxes, result.tips, result.totals][at][2]))],
    ["Bill", usd(result.subtotal), usd(result.tax), usd(result.tip), usd(result.total)],
  ], "the table in the worked example");
  // the prose around it
  for (const text of ["nachos for $13.50", "burger for $16.00", "pasta for $19.50", "salad for $12.00", "come to $61.00",
    "Tax is $5.49", "which is $10.98", "The bill is $77.47", "each person adds $4.50", "add up to $77.47"]) {
    assert.ok(page.includes(text), `the page says "${text}"`);
  }
  assert.ok(page.includes("Maya's comes to $1.845 and Leo's to $1.485"));
  assert.equal(calc.percentOf(6100, 900), 549, "the tax is 9% of the items");
  // tipping on the total instead
  const after = calc.calculate({ ...dinner, tipOnTax: true });
  assert.equal(after.tip, 1197);
  assert.equal(after.tip - result.tip, 99);
  assert.equal(sum(after.totals), after.total);
  assert.ok(page.includes("18% on the $61.00 before tax is $10.98") && page.includes("$66.49 with tax it's $11.97, just 99 cents more"));
});

// MARK: The page

check("the calculator's first answer is what the script works out from its first inputs", () => {
  const form = page.slice(page.indexOf("<form"), page.indexOf("</form>"));
  const people = [...form.matchAll(/<div class="ic-row" data-person="(p\d+)">[\s\S]*?name="person"[^>]*value="([^"]*)"/g)].map((m) => ({ id: m[1], name: m[2] }));
  assert.deepEqual(people.map((person) => person.name), ["Maya", "Sam", "Leo"]);
  const blocks = form.split('<div class="ic-item" data-item=').slice(1);
  const items = blocks.map((block) => ({
    name: block.match(/name="item"[^>]*value="([^"]*)"/)[1],
    price: calc.parseMinor(block.match(/name="price"[^>]*value="([^"]*)"/)[1], 2),
    who: [...block.matchAll(/<input type="checkbox" value="(p\d+)"( checked)?>/g)].filter((m) => m[2]).map((m) => people.findIndex((p) => p.id === m[1])),
    boxes: [...block.matchAll(/<input type="checkbox" value="(p\d+)"/g)].map((m) => m[1]),
    names: [...block.matchAll(/<span data-name="(p\d+)">([^<]*)<\/span>/g)].map((m) => [m[1], m[2]]),
  }));
  assert.equal(items.length, 4);
  for (const item of items) {
    assert.deepEqual(item.boxes, people.map((person) => person.id), `${item.name} has a box for each person, in order`);
    assert.deepEqual(item.names, people.map((person) => [person.id, person.name]), `${item.name}'s boxes are named`);
  }
  const value = (name) => form.match(new RegExp(`name="${name}"[^>]*value="([^"]*)"`))[1];
  const selected = (name) => form.match(new RegExp(`<select name="${name}">[\\s\\S]*?<option value="([^"]+)" selected>`))[1];
  assert.equal(selected("tax-mode"), "amount");
  assert.equal(selected("tip-on"), "subtotal");
  assert.equal(selected("currency"), "USD");
  const result = calc.calculate({
    people: people.length,
    items: items.map(({ price, who }) => ({ price, who })),
    tax: calc.parseMinor(value("tax"), 2),
    tipPoints: calc.parsePercent(value("tip")),
  });
  assert.deepEqual(plain(result), plain(calc.calculate(dinner)), "the form starts on the worked example");
  const rows = [...form.matchAll(/<tr data-person="(p\d+)"><th scope="row">([^<]*)<\/th>((?:<td[^>]*>[^<]*<\/td>){4})<\/tr>/g)];
  assert.equal(rows.length, people.length);
  rows.forEach(([, id, name, cells], index) => {
    assert.equal(id, people[index].id);
    assert.equal(name, people[index].name);
    const parts = Object.fromEntries([...cells.matchAll(/data-part="(\w+)">([^<]*)</g)].map((m) => [m[1], m[2]]));
    assert.deepEqual(parts, {
      items: usd(result.items[index]), tax: usd(result.taxes[index]), tip: usd(result.tips[index]), total: usd(result.totals[index]),
    }, `${name}'s row`);
  });
  const output = (name) => form.match(new RegExp(`data-out="${name}"[^>]*>([^<]*)<`))[1];
  assert.equal(output("subtotal"), usd(result.subtotal));
  assert.equal(output("tax"), usd(result.tax));
  assert.equal(output("tip"), usd(result.tip));
  assert.equal(output("total"), usd(result.total));
  assert.equal(unescape(output("detail")), `Everyone's totals add up to ${usd(sum(result.totals))}, exactly the bill with tax and tip.`);
  assert.ok(script.includes("`Everyone's totals add up to ${money(sum)}, exactly the bill with tax and tip.`"), "the script writes the same line");
});

check("the page is a guide with its own script and style, and enough to read", () => {
  const front = page.match(/^---\n([\s\S]*?)\n---\n/)[1];
  const meta = Object.fromEntries(front.split("\n").map((line) => [line.slice(0, line.indexOf(":")), line.slice(line.indexOf(":") + 1).trim()]));
  assert.equal(meta.title, "Split Bill by Item Calculator with Tax and Tip");
  assert.equal(meta.permalink, "/split-bill-by-item");
  assert.equal(meta.script, "/assets/split-by-item.js");
  assert.equal(meta.style, "/assets/split-by-item.css");
  assert.equal(meta.guide, "true");
  assert.equal(meta.published, "2026-12-08");
  assert.equal(meta.updated, "2026-12-08");
  assert.ok(meta.description.length >= 70 && meta.description.length <= 155, `the description is ${meta.description.length} characters`);
  assert.equal([...page.matchAll(/<h1>/g)].length, 1);
  assert.ok(/<form class="calc card" data-item-calculator hidden>/.test(page), "the form waits for the script");
  assert.ok(page.includes("<noscript>"));
  assert.ok(page.includes('<p class="calc-detail" data-out="detail" aria-live="polite" aria-atomic="true">'), "the summary line is announced");
  assert.equal((page.match(/aria-live/g) || []).length, 1, "only the summary line is live");
  assert.ok(page.includes("{% include get.html %}"));
  for (const link of ["/", "/bill-split-calculator", "/who-owes-who-calculator", "/split-travel-expenses"]) {
    assert.ok(page.includes(`href="${link}"`), `links ${link}`);
  }
  const prose = page.slice(page.indexOf("</noscript>")).replace(/<[^>]+>/g, " ").replace(/\{%[^%]*%\}/g, " ");
  const words = prose.split(/\s+/).filter((word) => /\w/.test(word)).length;
  assert.ok(words >= 400, `the guide has ${words} words`);
});

// MARK: What the script and style may do

check("the script never writes HTML, stores anything, talks to the network or animates", () => {
  for (const banned of [
    "innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(", "new Function",
    "localStorage", "sessionStorage", "indexedDB", "document.cookie", "fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket",
    ".animate(", "requestAnimationFrame", "setTimeout", "setInterval", "style.transition", "style.animation", "behavior: \"smooth\"", ".style",
  ]) {
    assert.ok(!script.includes(banned), `split-by-item.js uses ${banned}`);
  }
  assert.ok(!/<script|<style|style="|\son[a-z]+=/i.test(page), "the page runs nothing and styles nothing inline");
  assert.ok(!/https?:\/\//.test(script), "the script names no address");
});

check("the style uses ink.css colors only, lays out rows only and never moves", () => {
  const body = css.replace(/\/\*[\s\S]*?\*\//g, "");
  assert.ok(!/#[0-9a-f]{3,8}\b|rgba?\(|hsla?\(|oklch\(|(?<![\w-])(white|black|gray|grey|red|blue|green)(?![\w-])/i.test(body), "a raw color");
  assert.ok(!/transition|animation|scroll-behavior/.test(body), "motion");
  const ink = read(join(site, "assets", "ink.css"));
  for (const [, name] of body.matchAll(/var\((--[\w-]+)\)/g)) assert.ok(ink.includes(`${name}:`), `${name} isn't an ink.css token`);
  // buttons, chips, focus and placeholders are the calculators' shared controls in site.css
  assert.ok(!/button|focus|placeholder|accent-color|\.calc-(add|remove|chip)/.test(body), "split-by-item.css styles a control of its own");
});

check("on a small phone an item's name has a line of its own", () => {
  const small = css.match(/@media \(max-width: 374px\) \{([\s\S]*?)\n\}/)[1];
  assert.match(small, /\.ic-item-top \{ grid-template-columns: minmax\(0, 1fr\) auto; \}/);
  assert.match(small, /\.ic-item-top > \.ic-grow \{ grid-column: 1 \/ -1; \}/);
});

if (failures > 0) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
