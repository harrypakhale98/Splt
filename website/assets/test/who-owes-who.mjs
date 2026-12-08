// Checks the who owes who calculator: its arithmetic, its page and what its script may do.
//
//   node website/assets/test/who-owes-who.mjs
//
// The payments have to be the app's: the cases DebtSimplifierTests in Packages/SpltKit checks are
// checked here too, with a person's place in the list standing in for the app's person id. Over many
// random groups the balances add up to zero, the payments settle everyone exactly, never take more than
// one payment fewer than the people with open balances, and the exact search never does worse than the
// greedy pass. The worked examples on the page have to be what the script works out. Needs Node 18.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const site = join(here, "..", "..");
const read = (path) => readFileSync(path, "utf8");

const script = read(join(site, "assets", "who-owes-who.js"));
const page = read(join(site, "who-owes-who-calculator.html"));
const css = read(join(site, "assets", "who-owes-who.css"));

// the script hands its arithmetic to `module` when there is no page, so it can be checked here
const sandbox = { module: { exports: {} }, Math, Number, Array, String, Set, Map, Object };
// the calculator reads amounts with money.js, which the page loads first
vm.runInNewContext(readFileSync(new URL("../money.js", import.meta.url), "utf8"), sandbox);
vm.runInNewContext(script, sandbox);
const who = sandbox.module.exports;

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

// A small seeded generator, so a failure can be run again
function seeded(seed) {
  let state = seed >>> 0;
  const next = () => {
    state = (state + 0x6D2B79F5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  return { int: (low, high) => low + Math.floor(next() * (high - low + 1)), chance: (p) => next() < p };
}

// What everyone is left with after the payments: zero means settled
function remaining(balances, payments) {
  const left = balances.slice();
  for (const { from, to, amount } of payments) {
    left[from] += amount;
    left[to] -= amount;
  }
  return left;
}

function assertSettles(balances, label) {
  const payments = plain(who.settle(balances));
  const greedy = plain(who.greedy(balances));
  const open = balances.filter((amount) => amount !== 0).length;
  assert.ok(remaining(balances, payments).every((amount) => amount === 0), `${label}: payments leave a balance`);
  assert.ok(remaining(balances, greedy).every((amount) => amount === 0), `${label}: greedy leaves a balance`);
  assert.ok(payments.length <= Math.max(open - 1, 0), `${label}: ${payments.length} payments for ${open} open balances`);
  assert.ok(payments.length <= balances.length - 1 || balances.length === 0, `${label}: more than n - 1 payments`);
  assert.ok(payments.length <= greedy.length, `${label}: the exact search did worse than greedy`);
  assert.ok(payments.every((p) => Number.isSafeInteger(p.amount) && p.amount > 0 && p.from !== p.to), `${label}: a payment that isn't one`);
  const payers = new Set(payments.map((p) => p.from));
  assert.ok(payments.every((p) => !payers.has(p.to)), `${label}: someone both pays and is paid`);
  for (let index = 1; index < payments.length; index += 1) {
    const [a, b] = [payments[index - 1], payments[index]];
    assert.ok(a.amount > b.amount || (a.amount === b.amount && (a.from < b.from || (a.from === b.from && a.to < b.to))), `${label}: payments out of order`);
  }
  return payments;
}

// MARK: The app's own cases, from DebtSimplifierTests

check("nothing to settle", () => {
  assert.deepEqual(plain(who.settle([])), []);
  assert.deepEqual(plain(who.settle([0, 0, 0])), []);
});

check("two people need one payment", () => {
  assert.deepEqual(plain(who.settle([500, -500])), [{ from: 1, to: 0, amount: 500 }]);
});

check("a chain collapses to direct payments", () => {
  assert.deepEqual(plain(who.settle([-1000, 0, 1000])), [{ from: 0, to: 2, amount: 1000 }]);
});

check("one creditor, many debtors", () => {
  const payments = plain(who.settle([900, -300, -300, -300]));
  assert.equal(payments.length, 3);
  assert.ok(payments.every((p) => p.to === 0 && p.amount === 300));
});

check("greedy pairs the largest with the largest", () => {
  assert.deepEqual(plain(who.greedy([1000, 300, -800, -500])), [
    { from: 2, to: 0, amount: 800 },
    { from: 3, to: 1, amount: 300 },
    { from: 3, to: 0, amount: 200 },
  ]);
});

check("the exact search beats greedy when the group splits into circles", () => {
  const balances = [800, -800, -200, -700, 900];
  assert.equal(who.greedy(balances).length, 4);
  const payments = assertSettles(balances, "circles");
  assert.equal(payments.length, 3);
  assert.ok(payments.some((p) => p.from === 1 && p.to === 0 && p.amount === 800));
});

check("large groups fall back to greedy", () => {
  const balances = [...Array.from({ length: 7 }, (_, i) => 100 * (i + 1)), ...Array.from({ length: 7 }, (_, i) => -100 * (i + 1))];
  assert.equal(balances.length, 14);
  assert.deepEqual(plain(who.settle(balances)), plain(who.greedy(balances)));
  assertSettles(balances, "fourteen");
});

check("people who are even don't count toward the search limit", () => {
  assert.equal(who.settle([800, -800, -200, -700, 900, ...Array(15).fill(0)]).length, 3);
});

check("payments come largest first, then by who pays", () => {
  const payments = plain(who.settle([300, 300, -300, -300]));
  assert.deepEqual(payments.map((p) => p.amount), [300, 300]);
  assert.deepEqual(payments.map((p) => p.from), [2, 3]);
});

// MARK: Random groups

// Plain recursion over subsets, independent of the script's search
function maximumZeroSumGroups(values) {
  const best = (left) => {
    if (left === 0) return 0;
    const first = left & -left;
    let result = -Infinity;
    for (let subset = left; subset > 0; subset = (subset - 1) & left) {
      if ((subset & first) === 0) continue;
      let sum = 0;
      values.forEach((value, index) => { if (subset & (1 << index)) sum += value; });
      if (sum === 0) result = Math.max(result, best(left ^ subset) + 1);
    }
    return result;
  };
  return best((1 << values.length) - 1);
}

check("random balances settle exactly, in no more payments than greedy or n - 1", () => {
  const random = seeded(314);
  for (let run = 0; run < 1500; run += 1) {
    const count = random.int(2, 20);
    const values = Array.from({ length: count - 1 }, () => (random.chance(0.15) ? 0 : random.int(-5000, 5000)));
    values.push(-values.reduce((sum, value) => sum + value, 0));
    assertSettles(values, `run ${run}`);
  }
});

check("small groups get the true fewest payments", () => {
  const random = seeded(8);
  for (let run = 0; run < 400; run += 1) {
    const count = random.int(2, 9);
    const values = Array.from({ length: count - 1 }, () => random.int(-6, 6));
    values.push(-values.reduce((sum, value) => sum + value, 0));
    const open = values.filter((value) => value !== 0);
    const optimum = open.length === 0 ? 0 : open.length - maximumZeroSumGroups(open);
    assert.equal(who.settle(values).length, optimum, `[${values}]`);
  }
});

check("random groups of expenses balance to zero and settle to the cent", () => {
  const random = seeded(2026);
  for (let run = 0; run < 800; run += 1) {
    const people = random.int(who.MIN_PEOPLE, who.MAX_PEOPLE);
    const expenses = Array.from({ length: random.int(1, 15) }, () => {
      const sharers = Array.from({ length: people }, (_, person) => person).filter(() => random.chance(0.6));
      if (sharers.length === 0) sharers.push(random.int(0, people - 1));
      const amount = random.chance(0.1) ? random.int(100000000, 99999999999) : random.int(1, 500000);
      return { amount, payer: random.int(0, people - 1), sharers };
    });
    const result = plain(who.compute(people, expenses));
    const total = expenses.reduce((sum, expense) => sum + expense.amount, 0);
    assert.equal(result.total, total);
    assert.equal(result.paid.reduce((a, b) => a + b, 0), total);
    assert.equal(result.share.reduce((a, b) => a + b, 0), total);
    assert.equal(result.balance.reduce((a, b) => a + b, 0), 0, `run ${run}: balances don't add up to zero`);
    assert.ok(result.balance.every((amount, person) => amount === result.paid[person] - result.share[person]));
    assert.ok([...result.paid, ...result.share, ...result.balance].every(Number.isSafeInteger));
    assert.ok(result.payments.length <= people - 1);
    assert.deepEqual(result.payments, assertSettles(result.balance, `run ${run}`));
  }
});

check("an expense is shared to the cent, odd cents to the first people in the list", () => {
  assert.deepEqual(plain(who.split(10000, 3)), [3334, 3333, 3333]);
  for (const total of [1, 2, 7, 999, 10000, 12345, 99999999999]) {
    for (let people = 1; people <= who.MAX_PEOPLE; people += 1) {
      const parts = plain(who.split(total, people));
      assert.equal(parts.reduce((a, b) => a + b, 0), total);
      assert.ok(Math.max(...parts) - Math.min(...parts) <= 1);
      assert.ok(parts.every((part, index) => index === 0 || part <= parts[index - 1]));
    }
  }
  // the extra cent follows list order, not the order the boxes were ticked
  const result = plain(who.compute(3, [{ amount: 10000, payer: 0, sharers: [2, 1, 0] }]));
  assert.deepEqual(result.share, [3334, 3333, 3333]);
  assert.deepEqual(result.balance, [6666, -3333, -3333]);
});

check("amounts are read in minor units, as people type them", () => {
  const cases = [["96.40", 2, 9640], ["450.00", 2, 45000], ["1,234.56", 2, 123456], ["1.234,56", 2, 123456], ["12,5", 2, 1250],
    ["$40", 2, 4000], ["1,000", 2, 100000], ["1,000", 0, 1000], [".5", 2, 50], ["", 2, null], ["abc", 2, null], ["1234567890", 2, null]];
  for (const [text, digits, minor] of cases) assert.equal(who.parseMinor(text, digits), minor, `"${text}"`);
});

// MARK: The page

check("the weekend on the page is what the script works out", () => {
  // Sam, Priya and Alex; the cabin, the car and dinner, each split three ways
  const expenses = [
    { amount: who.parseMinor("450.00", 2), payer: 0, sharers: [0, 1, 2] },
    { amount: who.parseMinor("150.00", 2), payer: 1, sharers: [0, 1, 2] },
    { amount: who.parseMinor("90.00", 2), payer: 2, sharers: [0, 1, 2] },
  ];
  const result = plain(who.compute(3, expenses));
  assert.equal(result.total, 69000);
  assert.deepEqual(result.paid, [45000, 15000, 9000]);
  assert.deepEqual(result.share, [23000, 23000, 23000]);
  assert.deepEqual(result.balance, [22000, -8000, -14000]);
  assert.deepEqual(result.payments, [{ from: 2, to: 0, amount: 14000 }, { from: 1, to: 0, amount: 8000 }]);

  // the form starts with it, and its answer is in the page before the script runs
  ["Sam", "Priya", "Alex"].forEach((name, index) => assert.ok(page.includes(`placeholder="Person ${index + 1}" value="${name}"`), `the form doesn't start with ${name}`));
  for (const [what, amount] of [["Cabin", "450.00"], ["Car rental", "150.00"], ["Dinner", "90.00"]]) {
    assert.ok(page.includes(`value="${what}"`) && page.includes(`value="${amount}"`), `the form doesn't start with ${what}`);
  }
  // the big serif figure is money, what was spent; the count of payments is words
  assert.ok(page.includes('<p class="calc-each"><output data-out="total">$690.00</output></p>'));
  assert.ok(page.includes('data-out="detail" aria-live="polite" aria-atomic="true">2 payments settle everyone.</p>'));
  assert.ok(page.includes('<li><p class="share"><span>Alex pays Sam</span><span class="figure">$140.00</span></p></li>'));
  assert.ok(page.includes('<li><p class="share"><span>Priya pays Sam</span><span class="figure">$80.00</span></p></li>'));
  assert.ok(page.indexOf("Alex pays Sam") < page.indexOf("Priya pays Sam"), "the larger payment comes first");
  assert.ok(page.includes('<tr><th scope="row">Sam</th><td class="figure">$450.00</td><td class="figure">$230.00</td><td class="who-owed">Owed <span class="figure">$220.00</span></td></tr>'));
  assert.ok(page.includes('<tr><th scope="row">Priya</th><td class="figure">$150.00</td><td class="figure">$230.00</td><td class="who-owes">Owes <span class="figure">$80.00</span></td></tr>'));
  assert.ok(page.includes('<tr><th scope="row">Alex</th><td class="figure">$90.00</td><td class="figure">$230.00</td><td class="who-owes">Owes <span class="figure">$140.00</span></td></tr>'));

  // and the worked example says the same
  assert.ok(page.includes("The weekend cost $690, so each share is $230."));
  assert.ok(page.includes("Sam paid $450, so Sam is owed $220.") && page.includes("Priya paid $150, so Priya owes $80.") && page.includes("Alex paid $90, so Alex owes $140."));
  assert.ok(page.includes("Two payments settle it: Alex pays Sam $140 and Priya pays Sam $80."));
});

check("the weekend takes six payments cost by cost and three pair by pair, as the page says", () => {
  const expenses = [{ amount: 45000, payer: 0 }, { amount: 15000, payer: 1 }, { amount: 9000, payer: 2 }];
  const owed = new Map();
  let costByCost = 0;
  for (const { amount, payer } of expenses) {
    const parts = who.split(amount, 3);
    for (let person = 0; person < 3; person += 1) {
      if (person === payer) continue;
      costByCost += 1;
      const key = `${person}>${payer}`;
      owed.set(key, (owed.get(key) || 0) + parts[person]);
    }
  }
  assert.equal(costByCost, 6);
  const pairs = [];
  for (let a = 0; a < 3; a += 1) {
    for (let b = a + 1; b < 3; b += 1) {
      const net = (owed.get(`${a}>${b}`) || 0) - (owed.get(`${b}>${a}`) || 0);
      if (net > 0) pairs.push({ from: a, to: b, amount: net });
      if (net < 0) pairs.push({ from: b, to: a, amount: -net });
    }
  }
  // Priya pays Sam $100, Alex pays Sam $120, Alex pays Priya $20
  assert.deepEqual(pairs, [{ from: 1, to: 0, amount: 10000 }, { from: 2, to: 0, amount: 12000 }, { from: 2, to: 1, amount: 2000 }]);
  assert.ok(page.includes("Netting out each pair of friends still takes three: Priya pays Sam $100, Alex pays Sam $120, and Alex pays Priya $20."));
  assert.ok(page.includes("would take six payments"));
});

check("the five friends on the page take four payments largest to largest, and three in circles", () => {
  // Maya, Jo, Ben, Leo and Kim
  const balances = [9000, 8000, -8000, -7000, -2000];
  const greedy = plain(who.greedy(balances));
  assert.equal(greedy.length, 4);
  assert.deepEqual(plain(who.settle(balances)), [
    { from: 2, to: 1, amount: 8000 },
    { from: 3, to: 0, amount: 7000 },
    { from: 4, to: 0, amount: 2000 },
  ]);
  assert.ok(page.includes("Maya is owed $90, Jo is owed $80, Ben owes $80, Leo owes $70 and Kim owes $20."));
  assert.ok(page.includes("takes four payments"));
  for (const line of ["Ben pays Jo $80.", "Leo pays Maya $70.", "Kim pays Maya $20."]) assert.ok(page.includes(`<li>${line}</li>`), line);
});

check("the page names its script, its style and what search finds", () => {
  assert.ok(/^script: \/assets\/who-owes-who\.js$/m.test(page), "the page names its script");
  assert.ok(/^style: \/assets\/who-owes-who\.css$/m.test(page), "the page names its style");
  assert.ok(/^permalink: \/who-owes-who-calculator$/m.test(page));
  assert.ok(/^title: "Who Owes Who Calculator: Settle Group Expenses"$/m.test(page));
  assert.ok(/^guide: true$/m.test(page) && /^published: 2026-12-08$/m.test(page) && /^updated: 2026-12-08$/m.test(page));
  const description = page.match(/^description: (.+)$/m)[1];
  assert.ok(description.length >= 70 && description.length <= 155, `the description is ${description.length} characters`);
  assert.equal((page.match(/<h1>/g) || []).length, 1);
  assert.ok(page.includes("{% include get.html %}"));
  for (const link of ['href="/"', 'href="/split-travel-expenses"', 'href="/bill-split-calculator"', 'href="/debt-simplification"',
    'href="https://github.com/harrypakhale98/Splt/blob/main/Packages/SpltKit/Sources/SpltCore/Ledger/DebtSimplifier.swift"']) {
    assert.ok(page.includes(link), `the page doesn't link ${link}`);
  }
  assert.ok(!page.includes("Settle Up"), "the page names a feature heading as Settle Up");
  const words = page.split("</form>")[1].replace(/<[^>]+>|\{%[^%]*%\}/g, " ").split(/\s+/).filter((word) => /\w/.test(word));
  assert.ok(words.length >= 400, `only ${words.length} words after the calculator`);
});

check("the form is accessible: labels, named buttons, a live answer, hidden until the script runs", () => {
  assert.ok(/<form class="calc card who" data-who-owes-who hidden>/.test(page));
  assert.ok(page.includes("<noscript>"));
  assert.equal((page.match(/aria-live="polite" aria-atomic="true"/g) || []).length, 1, "only the summary line is live");
  assert.ok(/<p class="calc-detail" data-out="detail" aria-live="polite" aria-atomic="true">/.test(page));
  const form = page.split("</form>")[0];
  for (const control of form.match(/<(input|select)\b[^>]*>/g)) {
    const at = form.indexOf(control);
    assert.ok(form.lastIndexOf("<label", at) > form.lastIndexOf("</label>", at), `${control} has no label`);
  }
  for (const control of form.match(/<button\b[^>]*>[\s\S]*?<\/button>/g)) {
    assert.ok(/type="button"/.test(control), `${control} would submit`);
    assert.ok(/^<button[^>]*>(Add (person|expense)|Remove<span class="hidden"> [^<]+<\/span>)<\/button>$/.test(control), `${control} isn't Add or a named Remove`);
  }
  assert.ok(script.includes("next.querySelector(`[data-field=\"${field}\"]`).focus()"), "Remove moves focus to the next row");
});

// MARK: What the script and the style may do

check("the script never writes HTML, stores anything or talks to the network", () => {
  for (const banned of [
    "innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(", "new Function",
    "localStorage", "sessionStorage", "indexedDB", "document.cookie", "fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket", "import(",
  ]) {
    assert.ok(!script.includes(banned), `who-owes-who.js uses ${banned}`);
  }
});

check("nothing moves: no motion from script, style or the page", () => {
  for (const banned of [".animate(", "requestAnimationFrame", "setTimeout", "setInterval", "style.transition", "style.animation", "behavior: \"smooth\"", ".style."]) {
    assert.ok(!script.includes(banned), `who-owes-who.js uses ${banned}`);
  }
  assert.ok(!/<style|style="/i.test(page), "the page styles inline");
  assert.ok(!/\b(transition|animation|scroll-behavior)\s*:/.test(css), "who-owes-who.css moves something");
});

check("the style uses ink.css colors only, and buttons a finger can hit", () => {
  const ink = read(join(site, "assets", "ink.css"));
  assert.ok(!/#[0-9a-f]{3,8}\b|\brgba?\(|\bhsla?\(|\b(white|black)\b(?!-)/i.test(css), "who-owes-who.css has a raw color");
  for (const name of css.match(/var\(--[\w-]+\)/g)) {
    const variable = name.slice(4, -1);
    assert.ok(ink.includes(`${variable}:`) || read(join(site, "assets", "site.css")).includes(`${variable}:`), `${variable} isn't a token`);
  }
  // buttons, chips, focus and placeholders are the calculators' shared controls in site.css
  assert.ok(!/button|focus|placeholder|accent-color|\.calc-(add|remove|chip)/.test(css.replace(/\/\*[\s\S]*?\*\//g, "")), "who-owes-who.css styles a control of its own");
});

if (failures > 0) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
