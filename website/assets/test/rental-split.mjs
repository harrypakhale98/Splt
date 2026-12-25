// Checks the vacation rental split calculator: its arithmetic, the numbers on its page, and what its
// script and style may do.
//
//   node website/assets/test/rental-split.mjs
//
// The script hands its arithmetic to `module` when there is no page, so it runs here in a sandbox with
// no document, no network and no storage. Needs Node 18.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const site = join(here, "..", "..");
const read = (path) => readFileSync(path, "utf8");

const script = read(join(site, "assets", "rental-split.js"));
const style = read(join(site, "assets", "rental-split.css"));
const page = read(join(site, "vacation-rental-split-calculator.html"));
const layout = read(join(site, "_layouts", "default.html"));

const sandbox = { module: { exports: {} }, Math, Number, Array, String, Boolean };
// the calculator reads amounts with money.js, which the page loads first
vm.runInNewContext(readFileSync(new URL("../money.js", import.meta.url), "utf8"), sandbox);
vm.runInNewContext(script, sandbox);
const rental = sandbox.module.exports;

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
const sum = (values) => values.reduce((acc, value) => acc + value, 0);
const usd = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" });
const money = (minor) => usd.format(minor / 100);

// mulberry32, so every run checks the same cases
function seeded(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6D2B79F5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// MARK: The arithmetic

check("the allocator shares by weight, adds up, and gives leftover cents to the largest remainders", () => {
  assert.deepEqual(plain(rental.allocate(100, [1, 1, 1])), [34, 33, 33]);
  assert.deepEqual(plain(rental.allocate(120000, [3, 3, 3, 2, 2])), [27692, 27692, 27692, 18462, 18462]);
  assert.deepEqual(plain(rental.allocate(5, [0, 0])), [0, 0]);
  assert.deepEqual(plain(rental.allocate(7, [0, 1, 1])), [0, 4, 3]);
  // a rank changes only who gets a tied cent
  assert.deepEqual(plain(rental.allocate(2, [1, 1, 1], [2, 1, 0])), [0, 1, 1]);
  assert.deepEqual(plain(rental.longerFirst([1, 3, 2, 3])), [3, 0, 2, 1]);
});

const random = seeded(20261208);
const cases = [];
for (let index = 0; index < 4000; index += 1) {
  const booked = 1 + Math.floor(random() * (random() < 0.1 ? 365 : 14));
  const count = rental.MIN_GUESTS + Math.floor(random() * (rental.MAX_GUESTS - rental.MIN_GUESTS + 1));
  const big = random() < 0.1;
  const stay = Math.floor(random() * (big ? 99999999999 : random() < 0.1 ? 50 : 1000000));
  const fees = random() < 0.2 ? 0 : Math.floor(random() * (big ? 199999999998 : 100000));
  const nights = Array.from({ length: count }, () => 1 + Math.floor(random() * booked));
  const honored = nights.map(() => random() < 0.15);
  if (honored.every(Boolean)) honored[0] = false;
  cases.push({ stay, fees, nights, honored });
}

check(`every share adds up to the cent (${cases.length} seeded cases)`, () => {
  for (const { stay, fees, nights, honored } of cases) {
    const result = rental.calculate(stay, fees, nights, honored);
    const where = JSON.stringify({ stay, fees, nights, honored });
    assert.equal(sum(result.guests.map((guest) => guest.total)), stay + fees, where);
    assert.equal(sum(result.guests.map((guest) => guest.stay)), stay, where);
    assert.equal(sum(result.guests.map((guest) => guest.fees)), fees, where);
    assert.equal(sum(result.guests.map((guest) => guest.cover)), result.covered, where);
    assert.equal(result.personNights, sum(nights));
    for (const guest of result.guests) {
      for (const value of [guest.stay, guest.fees, guest.cover, guest.total]) {
        assert.ok(Number.isSafeInteger(value) && value >= 0, `${value} in ${where}`);
      }
      if (!guest.honored) assert.equal(guest.total, guest.stay + guest.fees + guest.cover, where);
      // within a cent of the exact share of the stay, and fees within a cent of even
      assert.ok(Math.abs(guest.stay * result.personNights - stay * guest.nights) < result.personNights, where);
      assert.ok(Math.abs(guest.fees * nights.length - fees) < nights.length, where);
    }
  }
});

check("a guest of honor pays nothing, and the others cover them by nights", () => {
  for (const { stay, fees, nights, honored } of cases) {
    const result = rental.calculate(stay, fees, nights, honored);
    const where = JSON.stringify({ stay, fees, nights, honored });
    const honors = result.guests.filter((guest) => guest.honored);
    for (const guest of honors) assert.equal(guest.total, 0, where);
    assert.equal(result.covered, sum(honors.map((guest) => guest.stay + guest.fees)), where);
    const payingNights = sum(result.guests.filter((guest) => !guest.honored).map((guest) => guest.nights));
    for (const guest of result.guests.filter((entry) => !entry.honored)) {
      assert.ok(Math.abs(guest.cover * payingNights - result.covered * guest.nights) < payingNights, where);
    }
    if (honors.length === 0) assert.equal(result.covered, 0);
  }
  assert.equal(rental.calculate(1000, 100, [2, 3], [true, true]), null, "nobody pays");
});

check("more nights never pays less, and the same nights pay within a few cents", () => {
  for (const { stay, fees, nights, honored } of cases) {
    const result = rental.calculate(stay, fees, nights, honored);
    const where = JSON.stringify({ stay, fees, nights, honored });
    const paying = result.guests.filter((guest) => !guest.honored);
    for (const a of paying) {
      for (const b of paying) {
        if (a.nights > b.nights) assert.ok(a.total >= b.total, `${a.nights} nights pay ${a.total}, ${b.nights} pay ${b.total} in ${where}`);
        // one cent at most from each of the three splits
        if (a.nights === b.nights) assert.ok(Math.abs(a.total - b.total) <= 3, where);
      }
    }
  }
});

check("the cost per person-night is the stay over the person-nights, rounded half up", () => {
  for (const [stay, nights, per, exact] of [[120000, [3, 3, 3, 2, 2], 9231, false], [120000, [4, 4, 4, 4], 7500, true], [1, [1, 1], 1, false], [0, [2, 2], 0, true], [5, [1, 1, 1, 1, 1, 1, 1, 1, 1, 1], 1, false]]) {
    const result = rental.calculate(stay, 0, nights, []);
    assert.equal(result.perNight, per, `${stay} over ${nights}`);
    assert.equal(result.exact, exact, `${stay} over ${nights}`);
  }
});

check("amounts are read in minor units, as people type them", () => {
  const cases = [["1200", 2, 120000], ["1,200.00", 2, 120000], ["1.200,50", 2, 120050], ["$150", 2, 15000],
    ["12,5", 2, 1250], ["1,000", 0, 1000], [".5", 2, 50], ["", 2, null], ["abc", 2, null], ["1234567890", 2, null]];
  for (const [text, digits, minor] of cases) assert.equal(rental.parseMinor(text, digits), minor, `"${text}"`);
});

// MARK: The page

const defaults = {
  stay: page.match(/name="stay"[^>]*value="([^"]*)"/)[1],
  cleaning: page.match(/name="cleaning"[^>]*value="([^"]*)"/)[1],
  other: (page.match(/name="other"[^>]*value="([^"]*)"/) || [, ""])[1],
  booked: Number(page.match(/name="nights"[^>]*value="([^"]*)"/)[1]),
  names: [...page.matchAll(/name="guest-name"[^>]*value="([^"]*)"/g)].map((match) => match[1]),
  nights: [...page.matchAll(/name="guest-nights"[^>]*value="([^"]*)"/g)].map((match) => Number(match[1])),
  honored: [...page.matchAll(/name="guest-honor"([^>]*)>/g)].map((match) => / checked/.test(match[1])),
};
const example = rental.calculate(
  rental.parseMinor(defaults.stay, 2),
  rental.parseMinor(defaults.cleaning, 2) + (defaults.other ? rental.parseMinor(defaults.other, 2) : 0),
  defaults.nights,
  defaults.honored,
);

check("the worked example: a 3-night $1,200 house, $150 cleaning, five guests, two for 2 nights", () => {
  assert.deepEqual(defaults.names, ["Maya", "Jordan", "Priya", "Sam", "Leo"]);
  assert.deepEqual(defaults.nights, [3, 3, 3, 2, 2]);
  assert.equal(defaults.booked, 3);
  assert.ok(defaults.nights.every((count) => count <= defaults.booked));
  assert.deepEqual(plain(example.guests.map((guest) => [guest.stay, guest.fees, guest.total])),
    [[27692, 3000, 30692], [27692, 3000, 30692], [27692, 3000, 30692], [18462, 3000, 21462], [18462, 3000, 21462]]);
  assert.equal(example.personNights, 13);
  assert.equal(example.perNight, 9231);
  for (const text of ["3 + 3 + 3 + 2 + 2 = 13", "$1,200 ÷ 13 = $92.31", "$1,200 × 3 ÷ 13 = $276.92", "$1,200 × 2 ÷ 13 = $184.62",
    "3 × $276.92 + 2 × $184.62 = $1,200.00", "$150 ÷ 5 = $30.00", ">$306.92</span> each", ">$214.62</span> each", "come to $1,350.00"]) {
    assert.ok(page.includes(text), `the page says "${text}"`);
  }
});

check("the guest of honor example: Maya's birthday", () => {
  const birthday = rental.calculate(120000, 15000, [3, 3, 3, 2, 2], [true, false, false, false, false]);
  assert.deepEqual(plain(birthday.guests.map((guest) => [guest.cover, guest.total])),
    [[0, 0], [9208, 39900], [9208, 39900], [6138, 27600], [6138, 27600]]);
  assert.equal(birthday.covered, 30692);
  for (const text of ["Her $306.92 is covered", "each add $92.08 and pay $399.00", "each add $61.38 and pay $276.00", "adds up to $1,350.00"]) {
    assert.ok(page.includes(text), `the page says "${text}"`);
  }
});

check("the answer is in the page before the script runs, as the script would write it", () => {
  const result = page.slice(page.indexOf('class="calc-result"'), page.indexOf("</form>"));
  assert.ok(result.includes(`<output data-out="per">${money(example.perNight)}</output>`));
  assert.ok(result.includes(`data-out="detail" aria-live="polite" aria-atomic="true">${rental.perNightDetail(example, money)}</p>`));
  assert.ok(result.includes(`data-out="check">${rental.checkLine(example, money)}</p>`));
  const rows = [...result.matchAll(/<li><p class="share"><span>([^<]*)<\/span><span class="figure">([^<]*)<\/span><\/p><p class="small">([^<]*)<\/p><\/li>/g)];
  assert.equal(rows.length, example.guests.length);
  rows.forEach(([, name, total, detail], index) => {
    const guest = example.guests[index];
    assert.equal(name, defaults.names[index]);
    assert.equal(total, money(guest.total));
    assert.equal(detail, rental.guestDetail(guest, 0, money));
  });
  assert.equal((page.match(/aria-live/g) || []).length, 1, "only the summary line is live");
  assert.ok(/<form class="calc card" data-rental hidden>/.test(page), "the form waits for the script");
  assert.ok(page.includes("<noscript>"));
});

check("each guest row has real labels and a named Remove button", () => {
  const rows = [...page.matchAll(/<fieldset class="guest" data-guest>([\s\S]*?)<\/fieldset>/g)].map((match) => match[1]);
  assert.equal(rows.length, 5);
  rows.forEach((row, index) => {
    assert.ok(row.includes(`<legend class="hidden">Guest ${index + 1}</legend>`));
    assert.equal((row.match(/<label/g) || []).length, 3);
    assert.ok(row.includes(`<button class="calc-remove" type="button" data-remove>Remove<span class="hidden"> ${defaults.names[index]}</span></button>`));
    assert.ok(row.includes('<label class="calc-switch">'));
    assert.ok(row.includes(`placeholder="Guest ${index + 1}"`));
    assert.ok(row.includes('type="checkbox" role="switch"'));
  });
  assert.ok(page.includes('<button class="calc-add" type="button" data-add>Add Guest</button>'));
  assert.ok(/<fieldset class="calc-group" data-guests>\s*<legend class="sh">Guests<\/legend>/.test(page), "the guests are a group with a legend");
});

check("the front matter names the script and the style, and says what the page is", () => {
  assert.ok(/^script: \/assets\/rental-split\.js$/m.test(page));
  assert.ok(/^style: \/assets\/rental-split\.css$/m.test(page));
  assert.ok(/^permalink: \/vacation-rental-split-calculator$/m.test(page));
  assert.ok(/^title: Vacation Rental Split Calculator by Nights Stayed$/m.test(page));
  assert.ok(/^guide: true$/m.test(page));
  const description = page.match(/^description: (.+)$/m)[1];
  assert.ok(description.length >= 70 && description.length <= 155, `the description is ${description.length} characters`);
  assert.ok(page.includes("{% include get.html %}"));
  for (const link of ["/split-travel-expenses", "/who-owes-who-calculator", "/bill-split-calculator", "/"]) {
    assert.ok(page.includes(`href="${link}"`), `links ${link}`);
  }
  const csp = layout.match(/http-equiv="Content-Security-Policy" content="([^"]+)"/)[1];
  assert.ok(/\{% if page\.script %\} script-src 'self'; require-trusted-types-for 'script';\{% endif %\}/.test(csp));
});

check("the guide is long enough to help: 400 words or more after the calculator", () => {
  const body = page.slice(page.indexOf("</noscript>"), page.indexOf("{% include get.html %}"));
  const words = body.replace(/<[^>]+>/g, " ").split(/\s+/).filter((word) => /\w/.test(word));
  assert.ok(words.length >= 400, `${words.length} words`);
});

// MARK: What the script and the style may do

check("the script never writes HTML, stores anything, talks to the network or animates", () => {
  for (const banned of [
    "innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(", "new Function",
    "localStorage", "sessionStorage", "indexedDB", "document.cookie", "fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket",
    ".animate(", "requestAnimationFrame", "setTimeout", "setInterval", "style.transition", "style.animation", "smooth",
    "import(", "require(", "http:", "https:",
  ]) {
    assert.ok(!script.includes(banned), `rental-split.js uses ${banned}`);
  }
});

check("the page runs nothing inline and styles nothing inline", () => {
  assert.ok(!/<script|<style|style=|\son[a-z]+=/i.test(page));
});

check("the style uses ink.css colors only, nothing moves, and the controls are site.css's", () => {
  const css = style.replace(/\/\*[\s\S]*?\*\//g, "");
  assert.ok(!/#[0-9a-f]{3,8}\b|rgba?\(|hsla?\(|oklch\(|(?<![\w-])(white|black)(?![\w-])/i.test(css), "a raw color");
  assert.ok(!/transition|animation|scroll-behavior|@keyframes/.test(css), "motion");
  const used = new Set([...css.matchAll(/var\((--[\w-]+)\)/g)].map((match) => match[1]));
  const ink = read(join(site, "assets", "ink.css"));
  for (const name of used) assert.ok(ink.includes(`${name}:`), `${name} isn't an ink.css token`);
  // buttons, the switch, focus and placeholders are the calculators' shared controls in site.css
  assert.ok(!/button|focus|placeholder|switch|min-height|border-radius/.test(css), "rental-split.css styles a control of its own");
  assert.ok(!style.includes(".sr-only"), "one visually hidden class, .hidden from site.css");
});

if (failures > 0) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
