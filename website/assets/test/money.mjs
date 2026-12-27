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
const { parseMinor, parsePercent, readMoney } = sandbox.SpltMoney;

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

const arabic = { decimal: "\u066B", grouping: "\u066C" };

check("an Arabic decimal mark is always the decimal point, never a thousands mark", () => expectAll([
  ["1\u066B500", "EUR", germany, 150], ["\u0661\u066B\u0665\u0660\u0660", "EUR", germany, 150], ["1\u066B234", "KWD", germany, 1234],
  ["\u20AC1\u066B500", "EUR", germany, 150], ["1\u066B000", "JPY", us, 1], ["1\u066B500", "JPY", us, null], ["1\u066B234", "EUR", germany, null],
  ["1\u066B500", "USD", us, 150], ["1\u066B500", "EUR", france, 150], ["1\u066B500", "KWD", arabic, 1500], ["12\u066B345", "KWD", swiss, 12345],
  // the point and the Arabic thousands mark still group where they did
  ["1.500", "EUR", germany, 150000], ["1.500", "JPY", us, 1500], ["1\u066C500", "EUR", arabic, 150000], ["1\u066C234\u066B50", "EUR", germany, 123450],
  ["\u0661\u066C\u0662\u0663\u0664", "KWD", arabic, 1234000], ["\u0661\u066B\u0662\u0663\u0664", "KWD", arabic, 1234],
]));

check("digits from any script read, not only a few", () => expectAll([
  ["\u0661\u0662.\u0665", "USD", us, 1250], ["\uFF11\uFF12", "USD", us, 1200], ["\u06F2\u06F5", "USD", us, 2500],
  // Myanmar, Gujarati, mathematical bold, Tamil, Tibetan, N'Ko and Adlam
  ["\u1041\u1042", "USD", us, 1200], ["\u0AE7\u0AE8.\u0AEB\u0AE6", "USD", us, 1250], ["\u{1D7CF}\u{1D7D0}", "USD", us, 1200],
  ["\u0BE7\u0BE8", "USD", us, 1200], ["\u0F29\u0F20", "USD", us, 9000], ["\u07C1\u07C2", "USD", us, 1200], ["\u{1E951}\u{1E952}", "JPY", us, 12],
  ["\u1041,\u1042\u1043\u1044.\u1045\u1040", "USD", us, 123450],
]));

check("every decimal digit Unicode has reads as its own value", () => {
  let seen = 0;
  for (let code = 0x80; code <= 0x1FFFF; code += 1) {
    const ch = String.fromCodePoint(code);
    if (!/\p{Nd}/u.test(ch)) continue;
    // digits come in runs of ten from zero, so the run's first digit tells where this one stands
    let first = code;
    while (/\p{Nd}/u.test(String.fromCodePoint(first - 1))) first -= 1;
    assert.equal(read(ch, "JPY", us), (code - first) % 10, `U+${code.toString(16)}`);
    seen += 1;
  }
  assert.ok(seen >= 600 && seen % 10 === 0, `${seen} digits`);
});

check("a separator and zeros is zero, also without minor units", () => expectAll([
  [".0", "JPY", us, 0], [",0", "JPY", us, 0], [".00", "KRW", us, 0], [",000", "JPY", germany, 0], ["\u00A5.0", "JPY", us, 0],
  [".00", "USD", us, 0], ["0.0", "JPY", us, 0], [".5", "JPY", us, null], [".05", "JPY", us, null], [".", "JPY", us, null],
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

// The app reads a percent with the reader it uses for amounts (AmountInput.hundredths), so these read there too.
check("percentages read digits from any script and the Arabic decimal mark, as amounts do", () => {
  for (const [text, points] of [
    ["\u0661\u0665", 1500], ["12\u066B5", 1250], ["\u0661\u0662\u066B\u0665", 1250], ["\u0661\u0662\u066B\u0665\u0660", 1250], ["\u06F1\u06F8%", 1800],
    ["\u1041\u1045", 1500], ["\u0AE7\u0AE8.\u0AEB", 1250], ["\uFF11\uFF10\uFF10", 10000], ["\u0661\u066B", 100], ["12\u066C5", 1250],
    ["\u200F\u0661\u0665", 1500], ["\u0661\u0665\u00A0%", 1500],
    // over 100 percent, three decimals, a minus and the Arabic percent sign (which the app does not read) stay refused
    ["\u0661\u0660\u0661", null], ["12\u066B345", null], ["\u2212\u0665", null], ["-\u0665", null], ["\u0661\u0665\u066A", null],
  ]) {
    assert.equal(parsePercent(text), points, `"${text}"`);
  }
});

// Each reading here is what AmountInput.basisPoints gives in that locale. A field left empty is 0.
check("a percentage reads as the app's percent field reads it, in the reader's locale", () => {
  for (const [text, separators, points] of [
    // three decimals that end in zero, and a percentage without its leading zero
    ["12.500", us, 1250], ["1\u066B500", us, 150], ["0,500", us, 50], ["100.000", us, 10000], [".5", us, 50], ["\u066B5", us, 50], [",5", germany, 50],
    ["12,500", germany, 1250], ["12.500", france, 1250], ["1\u066B500", germany, 150], ["1\u066C500", germany, 150],
    // the percent sign goes wherever it is, and symbols and codes are ignored as in an amount
    ["$15", us, 1500], ["% 15", us, 1500], ["%15", us, 1500], ["15 %", us, 1500], ["15%%", us, 1500], ["USD 15", us, 1500], ["15 percent", us, 1500], ["+15", us, 1500],
    ["", us, 0], ["  ", us, 0],
    // thousands in the reader's locale are far over 100 percent
    ["12.500", germany, null], ["100.000", germany, null], ["12,500", us, null], ["1,000", us, null], ["1\u066C500", us, null], ["1'000", swiss, null],
    ["100.01", us, null], ["8.875", us, null], ["0.005", us, null], ["$101", us, null],
    // a sign without a number is not 0 percent
    ["%", us, null], [" % ", us, null], ["$", us, null], [".", us, null],
    ["-15%", us, null], ["(15)", us, null], ["15x", us, null], ["1 5", us, null], ["15\u066A", us, null], ["\u066A15", us, null],
  ]) {
    assert.equal(parsePercent(text, separators), points, `"${text}" with ${JSON.stringify(separators)}`);
  }
  // with no locale given it reads as in English, as amounts do
  for (const [text, points] of [["12.500", 1250], [".5", 50], ["$15", 1500], ["12,500", null]]) assert.equal(parsePercent(text), points, `"${text}"`);
});

check("a percentage follows the browser's language, as the app follows the phone's", () => {
  const inGerman = { Intl, Number, Array, String, Object, navigator: { language: "de-DE" } };
  vm.runInNewContext(script, inGerman);
  for (const [text, points] of [["12,500", 1250], ["12.500", null], ["12,5", 1250], ["12.5", 1250]]) {
    assert.equal(inGerman.SpltMoney.parsePercent(text), points, `"${text}"`);
  }
});

check("an amount that is too large says so, whatever script its digits are in", () => {
  const problem = (text, digits = 2) => readMoney(text, digits, "USD", "the bill", true).problem;
  assert.equal(problem("123456789012"), "That amount is too large.");
  assert.equal(problem("\u0661\u0662\u0663\u0664\u0665\u0666\u0667\u0668\u0669\u0660\u0661\u0662"), "That amount is too large.");
  assert.equal(problem("\u0661\u0662\u0663\u0664\u0665\u0666\u0667\u0668\u0669\u0660\u0661\u0662\u066B\u0665\u0660"), "That amount is too large.");
  assert.equal(problem("\u0661\u066C\u0662\u0663\u0664\u066C\u0665\u0666\u0667\u066C\u0668\u0669\u0660\u066C\u0661\u0662\u0663"), "That amount is too large.");
  assert.equal(problem("\u1041".repeat(12)), "That amount is too large.");
  assert.equal(problem("\u0AE7".repeat(13), 0), "That amount is too large.");
  // a readable amount still reads, and an unreadable short one still asks to be checked
  assert.equal(readMoney("\u0661\u0662\u066B\u0665\u0660", 2, "USD", "the bill", true).value, 1250);
  assert.equal(readMoney("1000000000", 2, "USD", "the bill", true).value, 100000000000);
  assert.equal(problem("\u0661\u0662\u066B\u0665\u0660\u0665"), "Check the bill.");
  assert.equal(problem("\u0661\u0662x"), "Check the bill.");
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
