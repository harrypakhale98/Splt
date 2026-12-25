// Checks website/assets/money.js, the calculators' shared reader for typed amounts, against the app's
// own MoneyParserTests (Packages/SpltKit/Tests/SpltCoreTests/Money). The calculators refuse negative
// amounts, so where the app reads a negative number this expects null.
//
//   node website/assets/test/money.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const site = join(here, "..", "..");
const script = readFileSync(join(site, "assets", "money.js"), "utf8");
const sandbox = { Intl, Number, Array, String, Object };
vm.runInNewContext(script, sandbox);
const { parseMinor, parsePercent } = sandbox.SpltMoney;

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

const us = { decimal: ".", grouping: "," };
const germany = { decimal: ",", grouping: "." };
const france = { decimal: ",", grouping: " " };
const swiss = { decimal: ".", grouping: "’" };
const digitsOf = { USD: 2, EUR: 2, INR: 2, CHF: 2, AUD: 2, BRL: 2, ZAR: 2, JPY: 0, KRW: 0, KWD: 3, BHD: 3 };
const read = (text, code = "USD", separators = us) => parseMinor(text, digitsOf[code], separators);

function expectAll(cases) {
  for (const [text, code, separators, minor] of cases) {
    assert.equal(read(text, code, separators), minor, `"${text}" in ${code}`);
  }
}

check("plain numbers", () => expectAll([
  ["12", "USD", us, 1200], ["12.5", "USD", us, 1250], ["12.50", "USD", us, 1250], ["0.07", "USD", us, 7],
  [".5", "USD", us, 50], ["12.", "USD", us, 1200], ["0", "USD", us, 0], ["007.25", "USD", us, 725],
]));

check("a comma as the decimal point", () => expectAll([
  ["12,50", "USD", us, 1250], ["12,5", "USD", us, 1250], ["0,99", "USD", us, 99],
  ["12,50", "EUR", germany, 1250], ["12,5", "EUR", germany, 1250],
]));

check("thousands separators, Indian grouping, spaces and apostrophes", () => expectAll([
  ["1,234.50", "USD", us, 123450], ["1,234,567.89", "USD", us, 123456789], ["1.234,50", "EUR", germany, 123450],
  ["1.234.567,89", "EUR", germany, 123456789], ["1,234", "USD", us, 123400], ["1.234", "EUR", germany, 123400],
  ["1,234,567", "USD", us, 123456700], ["1,23,456.50", "INR", us, 12345650],
  ["1 234,56", "EUR", france, 123456], ["1 234,56", "EUR", france, 123456], ["1 234.56", "USD", us, 123456],
  ["1'234.50", "CHF", swiss, 123450], ["1’234.50", "CHF", swiss, 123450], ["12 345 678", "USD", us, 1234567800],
]));

check("a lone separator follows the locale and the currency", () => expectAll([
  ["1.234", "KWD", us, 1234], ["1,234", "KWD", us, 1234000], ["1,234", "KWD", germany, 1234], ["0.500", "KWD", us, 500],
  ["1234", "JPY", us, 1234], ["1,234", "JPY", us, 1234], ["1.234", "JPY", germany, 1234], ["12.0", "JPY", us, 12],
  ["¥1,234,567", "JPY", us, 1234567], ["12.5", "JPY", us, null], ["12,50", "KRW", us, null], ["96.40", "JPY", us, null],
  ["1.5", "KWD", us, 1500], ["12.345", "BHD", us, 12345], ["12.3456", "KWD", us, null],
]));

check("extra decimals must be zeros", () => expectAll([
  ["12.505", "USD", us, null], ["12,505", "USD", germany, null], ["12.500", "USD", us, 1250], ["12.5000000", "USD", us, 1250],
  ["12.345", "USD", us, null], ["0.125", "USD", us, null],
]));

check("a dash for no cents is not a minus", () => expectAll([
  ["12.-", "CHF", swiss, 1200], ["Fr. 12.–", "CHF", swiss, 1200], ["12,-", "EUR", germany, 1200],
]));

check("symbols and codes are ignored", () => expectAll([
  ["$12.50", "USD", us, 1250], ["$ 12.50", "USD", us, 1250], ["12.50 USD", "USD", us, 1250], ["USD 12.50", "USD", us, 1250],
  ["12,50 €", "EUR", germany, 1250], ["€1.234,50", "EUR", germany, 123450], ["  12.50  ", "USD", us, 1250],
  ["Rs. 12.50", "INR", us, 1250], ["Rs.12", "INR", us, 1200], ["A$12.50", "AUD", us, 1250], ["R$12.50", "BRL", us, 1250],
  ["R$ 12,50", "BRL", germany, 1250], ["R 50,00", "ZAR", { decimal: ",", grouping: " " }, 5000], ["+12.50", "USD", us, 1250],
]));

check("anything else is refused, never guessed: lone letters, exponents, minus signs (a run of letters is a currency code, as in the app)", () => expectAll([
  ["1.5k", "USD", us, null], ["5k", "USD", us, null], ["12a", "USD", us, null], ["12abc", "USD", us, 1200], ["1e3", "USD", us, null], ["abc", "USD", us, null],
  ["", "USD", us, null], ["   ", "USD", us, null], ["-12.50", "USD", us, null], ["-$12.50", "USD", us, null], ["$-12.50", "USD", us, null],
  ["12.50-", "USD", us, null], ["(12.50)", "USD", us, null], ["−12.50", "USD", us, null], ["-100", "USD", us, null],
  ["-12.-", "CHF", swiss, null], ["1,2,3", "USD", us, null],
]));

check("amounts stay far inside exact numbers", () => expectAll([
  ["1000000000", "USD", us, 100000000000], ["1000000000.01", "USD", us, null], ["1234567890", "USD", us, null],
  ["99999999999999999999", "JPY", us, null],
]));

check("percentages in basis points", () => {
  for (const [text, points] of [["15", 1500], ["12.5", 1250], ["12,5", 1250], ["18%", 1800], ["", 0], ["100", 10000], ["101", null], ["x", null], ["-5", null]]) {
    assert.equal(parsePercent(text), points, `"${text}"`);
  }
});

check("the script never writes HTML, stores anything or talks to the network", () => {
  for (const banned of ["innerHTML", "document.", "localStorage", "sessionStorage", "indexedDB", "fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket", "eval(", "new Function", "setTimeout", "setInterval"]) {
    assert.ok(!script.includes(banned), `uses ${banned}`);
  }
});

check("no calculator needs a browser newer than its BigInt, or it would show its first numbers for good", () => {
  for (const file of ["money.js", "calculator.js", "rent-split.js", "rental-split.js", "split-by-item.js", "who-owes-who.js"]) {
    const code = readFileSync(join(site, "assets", file), "utf8").replace(/^\s*\/\/.*$/gm, "");
    // Chrome 86 and Safari 14; Chrome 80 and Safari 13.1; Chrome 85 and Safari 14
    for (const newer of ["replaceChildren", "??", "?.", "||=", "replaceAll("]) assert.ok(!code.includes(newer), `${file} uses ${newer}`);
  }
});

if (failures > 0) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
