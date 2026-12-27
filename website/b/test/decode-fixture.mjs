// Checks the balance link page against links the app produced.
//
//   node website/b/test/decode-fixture.mjs           run the checks
//   node website/b/test/decode-fixture.mjs --pin-csp  rewrite the page's script hash after editing it
//
// fixture.txt and fixture-large.txt are written by BalanceLinkTests in SpltTests, so the Swift encoder
// and the page's decoder have to agree. The other way round, this writes reply-fixture.txt, a reply the
// page made, and BalanceReplyTests reads it. Needs Node 18 or later.

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";
import { deflateRawSync } from "node:zlib";

const here = dirname(fileURLToPath(import.meta.url));
const pagePath = join(here, "..", "index.html");
let page = readFileSync(pagePath, "utf8");

const scriptMatch = page.match(/<script>([\s\S]*?)<\/script>/);
assert.ok(scriptMatch, "the page has one inline script");
const script = scriptMatch[1];
const hash = createHash("sha256").update(script, "utf8").digest("base64");

if (process.argv.includes("--pin-csp")) {
  page = page.replace(/script-src 'sha256-[^']*'/, `script-src 'sha256-${hash}'`);
  writeFileSync(pagePath, page);
  console.log(`pinned script hash sha256-${hash}`);
  process.exit(0);
}

let failures = 0;
async function check(name, body) {
  try {
    await body();
    console.log(`ok   ${name}`);
  } catch (error) {
    failures += 1;
    console.log(`FAIL ${name}\n     ${error.message}`);
  }
}

// MARK: The page itself

await check("the CSP pins the inline script and allows nothing from other hosts", () => {
  const csp = page.match(/http-equiv="Content-Security-Policy" content="([^"]+)"/)[1];
  assert.ok(csp.includes(`script-src 'sha256-${hash}'`), "script hash is stale: run with --pin-csp");
  assert.ok(csp.startsWith("default-src 'none'"));
  assert.ok(!/https?:|\*|unsafe/.test(csp), "no hosts, wildcards or unsafe sources");
  assert.ok(!/<script[^>]+src=|<link[^>]+href="https?:/.test(page), "no external scripts or styles");
});

// The "Get Splt, free" handler navigates with window.location.href, where the
// anchor's rel="noopener noreferrer" doesn't apply, so this tag alone keeps
// the jump to the App Store free of a Referer.
await check("the page sends no referrer", () => {
  const head = page.replace(/<!--[\s\S]*?-->/g, "").split("</head>")[0];
  assert.ok(head.includes('<meta name="referrer" content="no-referrer">'), "missing the no-referrer meta tag");
});

await check("the script never writes HTML", () => {
  for (const banned of ["innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(", "new Function"]) {
    assert.ok(!script.includes(banned), `uses ${banned}`);
  }
});

await check("the stylesheet loads nothing from other hosts", () => {
  for (const file of [join(here, "..", "balance.css"), join(here, "..", "..", "assets", "ink.css")]) {
    const css = readFileSync(file, "utf8");
    assert.ok(!/url\(\s*["']?(https?:|\/\/)/.test(css), file);
    assert.ok(!/@import/.test(css), file);
  }
});

// MARK: Decoding

const sandbox = { atob, btoa, Blob, CompressionStream, DecompressionStream, TextDecoder, TextEncoder, URL, Intl, console };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
const page$ = sandbox.SpltBalanceLink;
page$.setLocale("en-GB");

const fragmentOf = (file) => readFileSync(join(here, file), "utf8").trim().split("#")[1];
const smallLink = readFileSync(join(here, "fixture.txt"), "utf8").trim();
const largeLink = readFileSync(join(here, "fixture-large.txt"), "utf8").trim();

await check("decodes the app's fixture", async () => {
  assert.ok(smallLink.startsWith("https://splt-app.com/b/#"));
  const snapshot = await page$.decodeFragment(fragmentOf("fixture.txt"));
  assert.equal(snapshot.name, "Lisbon trip <b>");
  assert.deepEqual(Array.from(snapshot.members, (m) => m.name), ["Maya", "Leo", "Priya", "Zoë Ångström"]);
  assert.deepEqual(Array.from(snapshot.members, (m) => m.hue), [0, 5, 10, 2]);
  assert.equal(snapshot.members[3].left, true);
  assert.equal(snapshot.sharedBy, 0);
  assert.equal(snapshot.createdAt.toISOString(), "2026-11-10T18:40:00.000Z");
  assert.match(page$.subtitle(snapshot), /^7\s?–\s?14 Nov · 3 members$/u);
  assert.equal(snapshot.expenses.length, 2);
  assert.equal(snapshot.expenses[1].title, "<img src=x onerror=alert(1)>");
});

await check("Leo pays Maya €84.20", async () => {
  const snapshot = await page$.decodeFragment(fragmentOf("fixture.txt"));
  const leo = page$.describePerson(snapshot, 1);
  assert.equal(leo.pays.length, 1);
  assert.equal(snapshot.members[leo.pays[0].to].name, "Maya");
  assert.equal(page$.money(snapshot, leo.paysTotal[0].amount, leo.paysTotal[0].currency), "€84.20");
  const dinner = page$.expenseFor(snapshot.expenses[0], 1);
  assert.equal(dinner.net, -2400);
  const maya = page$.describePerson(snapshot, 0);
  assert.equal(maya.pays.length, 0);
  assert.equal(maya.gets.length, 2);
  const priya = page$.describePerson(snapshot, 2);
  assert.deepEqual(
    Array.from(priya.paysTotal, (part) => page$.money(snapshot, part.amount, part.currency)),
    ["€15.00", "JP¥1,200"]
  );
});

await check("decodes a large group", async () => {
  const snapshot = await page$.decodeFragment(fragmentOf("fixture-large.txt"));
  assert.equal(snapshot.members.length, 30);
  assert.equal(snapshot.expenses.length, 10);
  assert.equal(snapshot.expenses[0].shares.length, 30);
});

// MARK: Links that don't open

const pack = (value) => deflateRawSync(Buffer.from(typeof value === "string" ? value : JSON.stringify(value)))
  .toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const valid = { v: 1, n: "Flat", c: [["EUR", 2]], m: [["A", 0, 0], ["B", 1, 0]], x: [[0, 1, 500, 0]], s: 0, t: 1794336000 };

async function problem(fragment) {
  try {
    await page$.decodeFragment(fragment);
  } catch (error) {
    assert.equal(error.constructor.name, "LinkProblem", `threw ${error}`);
    return error.kind;
  }
  assert.fail("decoded a bad link");
}

await check("accepts a minimal hand-made link", async () => {
  const snapshot = await page$.decodeFragment(pack(valid));
  assert.equal(snapshot.expenses, null);
});

const joinID = "0E1F2A3B-4C5D-4E6F-8A9B-0C1D2E3F4A5B";
const joined = { ...valid, j: ["https://www.icloud.com/share/0AbCdEfGh", 1, joinID] };

await check("reads an invite made for one member", async () => {
  const snapshot = await page$.decodeFragment(pack(joined));
  assert.equal(snapshot.join.person, 1);
  assert.equal(snapshot.join.id, joinID);
  assert.equal(page$.joinLink(snapshot.join, "B"),
    "splt://join?share=" + encodeURIComponent("https://www.icloud.com/share/0AbCdEfGh") + "&as=" + joinID + "&name=B");
  assert.equal((await page$.decodeFragment(pack(valid))).join, null);
});

await check("an invite with the all-zero id names nobody, so older versions don't ask for a name", async () => {
  const share = "https://www.icloud.com/share/0AbCdEfGh";
  const plain = "splt://join?share=" + encodeURIComponent(share);
  const noID = "00000000-0000-0000-0000-000000000000";
  const one = await page$.decodeFragment(pack({ ...valid, j: [share, 1, noID] }));
  assert.equal(page$.joinLink(one.join, "B"), plain);
  const group = await page$.decodeFragment(pack({ ...valid, k: [share, [[0, noID], [1, joinID]]] }));
  assert.equal(page$.joinLink({ url: share, id: group.groupJoin.seats[0].id }, "A"), plain);
  assert.equal(page$.joinLink({ url: share, id: group.groupJoin.seats[1].id }, "B"),
    plain + "&as=" + joinID + "&name=B");
  // an id that only starts or ends with zeros is a real one
  const almost = "00000000-0000-0000-0000-000000000001";
  assert.equal(page$.joinLink({ url: share, id: almost }, "B"), plain + "&as=" + almost + "&name=B");
});

await check("refuses invites that aren't iCloud's", async () => {
  const cases = {
    "another host": ["https://evil.example/share/x", 1, joinID],
    "lookalike host": ["https://icloud.com.evil.example/x", 1, joinID],
    "plain http": ["http://www.icloud.com/share/x", 1, joinID],
    "script url": ["javascript:alert(1)", 1, joinID],
    "nobody": ["https://www.icloud.com/share/x", 9, joinID],
    "bad id": ["https://www.icloud.com/share/x", 1, "not-an-id"],
    "short": ["https://www.icloud.com/share/x", 1]
  };
  for (const [name, j] of Object.entries(cases)) {
    const kind = await problem(pack({ ...valid, j }));
    assert.ok(kind === "broken", `${name}: ${kind}`);
  }
});

await check("reads one invite for the whole group chat", async () => {
  const group = { ...valid, k: ["https://www.icloud.com/share/0AbCdEfGh", [[1, joinID]]] };
  const snapshot = await page$.decodeFragment(pack(group));
  assert.equal(snapshot.join, null);
  assert.equal(snapshot.groupJoin.seats.length, 1);
  assert.equal(snapshot.groupJoin.seats[0].person, 1);
  assert.equal(page$.joinLink({ url: snapshot.groupJoin.url, id: null }, "B"),
    "splt://join?share=" + encodeURIComponent("https://www.icloud.com/share/0AbCdEfGh"));
  assert.equal(page$.joinLink({ url: snapshot.groupJoin.url, id: joinID }, "Hana Sato"),
    "splt://join?share=" + encodeURIComponent("https://www.icloud.com/share/0AbCdEfGh") + "&as=" + joinID + "&name=Hana%20Sato");
  const cases = {
    "nobody waiting, on another host": ["https://evil.example/x", []],
    "no list": ["https://www.icloud.com/share/x"],
    "null for the list": ["https://www.icloud.com/share/x", null],
    "more than the link and the list": ["https://www.icloud.com/share/x", [], []],
    "not a list": "https://www.icloud.com/share/x",
    "empty": [],
    "seat for nobody": ["https://www.icloud.com/share/x", [[9, joinID]]],
    "seat without id": ["https://www.icloud.com/share/x", [[1]]],
    "another host": ["https://evil.example/x", [[1, joinID]]]
  };
  for (const [name, k] of Object.entries(cases)) {
    const kind = await problem(pack({ ...valid, k }));
    assert.ok(kind === "broken", `${name}: ${kind}`);
  }
});

await check("reads a group invite with nobody waiting", async () => {
  const snapshot = await page$.decodeFragment(pack({ ...valid, k: ["https://www.icloud.com/share/0AbCdEfGh", []] }));
  assert.equal(snapshot.join, null);
  assert.equal(snapshot.groupJoin.url, "https://www.icloud.com/share/0AbCdEfGh");
  assert.equal(snapshot.groupJoin.seats.length, 0);
});

await check("opens names and titles the app clipped, however many emoji they hold", async () => {
  // the app keeps 40 characters of a name and 60 of a title, and one family emoji is 11 UTF-16 units
  const family = "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}\u200D\u{1F466}";
  const name = family.repeat(39) + "…";
  const title = family.repeat(59) + "…";
  const snapshot = await page$.decodeFragment(pack({
    ...valid, n: title, m: [[name, 0, 0], ["B", 1, 0]],
    e: [[title, "2026-11-01", 0, 1000, [[0, 1000]], [[0, 500], [1, 500]]]],
    i: [[0, [[title, 1000, [0, 1]]]]]
  }));
  assert.equal(snapshot.members[0].name, name);
  assert.equal(snapshot.expenses[0].title, title);
  assert.equal(snapshot.expenses[0].items[0].name, title);
  assert.equal(snapshot.name, title);
  // a reply carries the same names back
  const reply = { v: 1, r: "Qm9vdHN0cmFwUmVwbHlDb2Rl", g: title, a: 1, t: 1794336000, u: [[0, name], [1, "B"]], c: ["EUR", 2], m: 500, k: "e", n: title, d: "2026-11-01", p: 0, w: [0, 1] };
  const back = page$.validateReply(reply);
  assert.equal(back.names.get(0), name);
  assert.equal(back.title, title);
  // a family with skin tones is one character and 19 UTF-16 units, and the app keeps 40 of them
  const toned = "\u{1F468}\u{1F3FB}\u200D\u{1F469}\u{1F3FB}\u200D\u{1F467}\u{1F3FB}\u200D\u{1F466}\u{1F3FB}";
  const tonedName = toned.repeat(40);
  const tonedSnapshot = await page$.decodeFragment(pack({ ...valid, m: [[tonedName, 0, 0], ["B", 1, 0]] }));
  assert.equal(tonedSnapshot.members[0].name, tonedName);
  // a Hindi title the app kept at 60 characters opens even where the browser splits each joined letter
  const joined = "\u0915\u094D\u0937".repeat(60);
  const hindi = await page$.decodeFragment(pack({ ...valid, n: joined }));
  assert.equal(hindi.name, joined);
  // far more characters than the app keeps is a broken link
  assert.equal(await problem(pack({ ...valid, m: [["x".repeat(81), 0, 0]] })), "broken");
});

await check("initials match the app", () => {
  assert.equal(page$.initial("Hana Sato"), "HS");
  assert.equal(page$.initial("Priya"), "P");
  assert.equal(page$.initial("  maya   de la Cruz "), "MC");
  // a character made of several code points stays whole, as in AvatarStyle.initials
  assert.equal(page$.initial("\u{1F469}\u200D\u{1F373} Kitchen"), "\u{1F469}\u200D\u{1F373}K");
  assert.equal(page$.initial("Team \u{1F1F5}\u{1F1F9}"), "T\u{1F1F5}\u{1F1F9}");
  assert.equal(page$.initial("e\u0301lodie"), "E\u0301");
  assert.equal(page$.initial("   "), "?");
  // one character can be a thousand joined emoji, so the disc hides what doesn't fit
  assert.match(readFileSync(join(here, "..", "balance.css"), "utf8"), /^\.av \{[^}]*overflow: hidden;/m);
});

await check("refuses broken and hostile links calmly", async () => {
  const smallFragment = fragmentOf("fixture.txt");
  const cases = {
    "not base64": "abc$%",
    "cut short": smallFragment.slice(0, smallFragment.length / 2),
    "not deflate": "AAAAAAAAAAAA",
    "not JSON": pack("hello"),
    "a list": pack([1, 2]),
    "no version": pack({ ...valid, v: undefined }),
    "member as object": pack({ ...valid, m: [{ name: "A" }] }),
    "hue out of range": pack({ ...valid, m: [["A", 12, 0], ["B", 1, 0]] }),
    "transfer to nobody": pack({ ...valid, x: [[0, 5, 500, 0]] }),
    "paying yourself": pack({ ...valid, x: [[0, 0, 500, 0]] }),
    "negative transfer": pack({ ...valid, x: [[0, 1, -5, 0]] }),
    "fractional amount": pack({ ...valid, x: [[0, 1, 5.5, 0]] }),
    "bad currency": pack({ ...valid, c: [["<script>", 2]] }),
    "sharer out of range": pack({ ...valid, s: 7 }),
    "empty name": pack({ ...valid, n: "   " }),
    "name as HTML object": pack({ ...valid, n: { toString: 1 } }),
    "bad day": pack({ ...valid, d: ["2026-02-30", "2026-03-01"] }),
    "expense share for nobody": pack({ ...valid, e: [["X", "2026-11-01", 0, 100, [[0, 100]], [[9, 100]]]] }),
    "huge payload": pack({ ...valid, n: "x".repeat(300000) })
  };
  for (const [name, fragment] of Object.entries(cases)) {
    const kind = await problem(fragment);
    assert.ok(kind === "broken", `${name}: ${kind}`);
  }
  assert.equal(await problem(pack({ ...valid, v: 2 })), "newer");
});

// MARK: Replies

const token = "Qm9vdHN0cmFwUmVwbHlDb2Rl";
const replyable = { ...valid, n: "Lisbon trip", c: [["EUR", 2], ["JPY", 0]], m: [["Maya", 0, 0], ["Leo", 5, 0], ["Priya", 10, 0]], x: [[1, 0, 8420, 0]], r: token };

await check("reads a reply code and refuses a bad one", async () => {
  assert.equal((await page$.decodeFragment(pack(replyable))).reply, token);
  assert.equal((await page$.decodeFragment(pack(valid))).reply, null);
  for (const r of ["short", "has spaces in it here", "x".repeat(44), 12345678901234567890, "<script>alert(1)</script>"]) {
    assert.equal(await problem(pack({ ...valid, r })), "broken", String(r));
  }
});

await check("reads amounts the way people type them", () => {
  const cases = [
    ["24.50", 2, 2450], ["24,50", 2, 2450], ["24", 2, 2400], ["24.5", 2, 2450], ["€ 24,50", 2, 2450],
    ["1,234.50", 2, 123450], ["1.234,50", 2, 123450], ["1 234,50", 2, 123450], ["1,500", 2, 150000],
    ["1,500", 0, 1500], ["1500", 0, 1500], [".5", 2, 50], ["24.", 2, 2400], ["1.234", 3, 1234],
    // a lone comma before three digits groups thousands where the browser groups with a comma, also in a
    // three-decimal currency; extra decimals that are zeros are fine, as in the app
    ["1,234", 3, 1234000], ["10.500", 2, 1050], ["1,23,456", 2, 12345600]
  ];
  for (const [typed, digits, minor] of cases) assert.equal(page$.parseAmount(typed, digits), minor, typed);
  for (const [typed, digits] of [
    ["", 2], ["0", 2], ["abc", 2], ["24.5055", 2], ["1.5", 0], ["12,34,56", 2], ["-5", 2], ["\u22125", 2], ["1e3", 2],
    ["1000000000000", 2], ["10.005", 2], ["24.505", 2], ["0,500", 0], ["1.2.3,45.6", 2]
  ]) {
    assert.equal(page$.parseAmount(typed, digits), null, typed);
  }
  // in Germany a dot groups thousands and a comma is the decimal point
  page$.setLocale("de-DE");
  try {
    for (const [typed, digits, minor] of [["24.505", 2, 2450500], ["1.234", 3, 1234000], ["1,234", 3, 1234], ["10,5", 2, 1050]]) {
      assert.equal(page$.parseAmount(typed, digits), minor, `de-DE ${typed}`);
    }
    assert.equal(page$.parseAmount("10,005", 2), null, "de-DE 10,005");
    // what the page fills in and suggests reads back the same, also in a three-decimal currency
    assert.equal(page$.plainAmount(8400, 3), "8,400");
    assert.equal(page$.parseAmount(page$.plainAmount(8400, 3), 3), 8400);
    assert.equal(page$.parseAmount(page$.plainAmount(2450, 3), 3), 2450);
  } finally {
    page$.setLocale("en-GB");
  }
  assert.equal(page$.plainAmount(8420, 2), "84.20");
  assert.equal(page$.plainAmount(1200, 0), "1200");
  // Spain and Italy group with a dot, though they print 1234 with no mark
  for (const locale of ["es-ES", "it-IT"]) {
    page$.setLocale(locale);
    try {
      for (const [typed, digits, minor] of [["1.500", 2, 150000], ["1.234", 2, 123400], ["24,50", 2, 2450]]) {
        assert.equal(page$.parseAmount(typed, digits), minor, `${locale} ${typed}`);
      }
    } finally {
      page$.setLocale("en-GB");
    }
  }
});

await check("refuses an amount it can't read for certain, as the app does", () => {
  for (const typed of [
    "12 50", "1 23", "12 5", "1234 567", "0 500", "12  500", "12'50", "1 234 56", "1 234.5.6", "5k", "5 k", "1.5k", "k5", "12a",
    "(5)", "($12.50)", "5-", "$-5", "\u20135", "5/2", "50%", "#5", "5 + 5", "1.2.3", "."
  ]) {
    assert.equal(page$.parseAmount(typed, 2), null, typed);
  }
  for (const [typed, minor] of [
    ["1 234", 123400], ["1\u202F234,50", 123450], ["1'234.50", 123450], ["1\u2019234.50", 123450], ["12 345 678", 1234567800],
    ["12.-", 1200], ["Fr. 12.\u2013", 1200], ["R 50", 5000], ["R$12.50", 1250], ["A$ 5", 500], ["Rs.12", 1200], ["12.50 EUR", 1250], ["+5", 500]
  ]) {
    assert.equal(page$.parseAmount(typed, 2), minor, typed);
  }
  assert.equal(page$.parseAmount("999999999999.99", 2), 99999999999999);
});

// The calculators' reader is checked against the app's own MoneyParserTests, so the page has to agree with it.
await check("reads amounts exactly as the calculators' copy of the app's reader does (40,000 seeded amounts)", () => {
  const box = { Intl };
  vm.runInNewContext(readFileSync(join(here, "..", "..", "assets", "money.js"), "utf8"), box);
  const { parseMinor, separatorsFor } = box.SpltMoney;
  let seed = 20261223;
  const next = (count) => { seed = (Math.imul(seed, 1103515245) + 12345) >>> 0; return Math.floor((seed / 4294967296) * count); };
  const pieces = ["0", "1", "5", "12", "50", "234", "500", "007", ".", ",", ".", ",", " ", "'", "\u2019", "\u00A0", "-", "\u2212", "(", ")", "+", "k", "R", "Rs", "EUR", "$", "\u20AC", "\u0665", "%",
    // the Arabic decimal mark, which never groups thousands, and digits from scripts far from Arabic's
    "\u066B", "\u1042", "\u0AE8"];
  let readable = 0;
  try {
    for (const locale of ["en-GB", "de-DE", "fr-FR", "de-CH", "es-ES", "en-IN", "pt-BR", "ar-KW"]) {
      page$.setLocale(locale);
      const marks = separatorsFor(locale);
      for (let turn = 0; turn < 5000; turn++) {
        const typed = Array.from({ length: 1 + next(6) }, () => pieces[next(pieces.length)]).join("");
        const digits = [0, 2, 3][next(3)];
        const minor = parseMinor(typed, digits, marks);
        // the calculators stop at a billion, and only they take a zero
        if (minor === null && page$.parseAmount(typed, digits) > 100000000000) continue;
        assert.equal(page$.parseAmount(typed, digits), minor || null, `${locale} ${digits} digits "${typed}"`);
        if (minor) readable++;
      }
    }
  } finally {
    page$.setLocale("en-GB");
  }
  assert.ok(readable > 4000, `only ${readable} amounts could be read`);
});

await check("reads amounts typed in Arabic-Indic and Persian digits", () => {
  assert.equal(page$.parseAmount("\u0661\u0662\u066B\u0665\u0660", 2), 1250);
  assert.equal(page$.parseAmount("\u06F2\u06F5", 2), 2500);
  assert.equal(page$.parseAmount("\u200F\u0662\u0665\u200F", 2), 2500);
  // Gujarati, Tamil, Telugu and Myanmar digits, and digits from two scripts at once
  assert.equal(page$.parseAmount("\u0AE8\u0AEB", 2), 2500);
  assert.equal(page$.parseAmount("\u0BE8\u0BEB", 2), 2500);
  assert.equal(page$.parseAmount("\u0C68\u0C6B", 2), 2500);
  assert.equal(page$.parseAmount("\u1042\u1045", 2), 2500);
  assert.equal(page$.parseAmount("12\u0AEB", 2), 12500);
  // an Arabic decimal mark is the decimal point, also before three digits
  page$.setLocale("ar-KW");
  try {
    assert.equal(page$.parseAmount("\u0661\u066B\u0662\u0663\u0664", 3), 1234);
    assert.equal(page$.parseAmount("\u0661\u066C\u0662\u0663\u0664\u066B\u0665", 3), 1234500);
  } finally {
    page$.setLocale("en-GB");
  }
});

await check("says you owe for your side of an expense", () => {
  assert.ok(page.includes("\"you owe\", \"owe\")"), "an expense you owe on says you owe");
  assert.ok(!page.includes("borrowed"), "the page says borrowed");
});

await check("an amount the page writes reads back the same in every locale", () => {
  try {
    // ar-KW has an Arabic decimal mark, so the page writes a point there, which reads the same
    for (const locale of ["en-GB", "de-DE", "nl-NL", "pt-BR", "fr-FR", "de-CH", "es-ES", "it-IT", "ar-KW"]) {
      page$.setLocale(locale);
      for (const digits of [0, 2, 3]) {
        for (const minor of [1, 99, 2450, 8400, 123456]) {
          const written = page$.plainAmount(minor, digits);
          assert.equal(page$.parseAmount(written, digits), minor, `${locale} ${digits} digits "${written}"`);
        }
      }
    }
  } finally {
    page$.setLocale("en-GB");
  }
});

// Maya shared it and Leo is in. Zoë left and Leo still owes her. Sam left, and Maya still owes him.
const departed = {
  ...replyable,
  m: [["Maya", 0, 0], ["Leo", 5, 0], ["Zoë", 2, 0, 1], ["Sam", 3, 0, 1]],
  x: [[1, 0, 8420, 0], [1, 2, 5000, 0], [0, 3, 700, 0]]
};

await check("someone who left can send a payment but not an expense", async () => {
  const snapshot = await page$.decodeFragment(pack(departed));
  assert.equal(page$.canAddExpense(snapshot, 1), true);
  assert.equal(page$.canAddExpense(snapshot, 2), false);
  assert.equal(page$.canAddExpense(snapshot, 0), false, "the person who shared it");
  const closed = await page$.decodeFragment(pack({ ...departed, r: undefined }));
  assert.equal(page$.canAddExpense(closed, 1), false, "a link that takes no replies");
});

await check("a payment can go to someone who left only while you owe each other", async () => {
  const snapshot = await page$.decodeFragment(pack(departed));
  assert.deepEqual(Array.from(page$.paymentTargets(snapshot, 1), (entry) => entry.index), [0, 2]);
  // Zoë can pay those still in the group, and Maya can pay Sam back but not Zoë
  assert.deepEqual(Array.from(page$.paymentTargets(snapshot, 2), (entry) => entry.index), [0, 1]);
  assert.deepEqual(Array.from(page$.paymentTargets(snapshot, 0), (entry) => entry.index), [1, 3]);
});

await check("a refund reads as paid back, never as a negative amount", async () => {
  const refund = { ...replyable, e: [["Returned tickets", "2026-11-01", 0, -2000, [[0, -2000]], [[0, -1000], [1, -1000]]]] };
  const snapshot = await page$.decodeFragment(pack(refund));
  const expense = snapshot.expenses[0];
  const everyone = page$.paidLabel(snapshot, expense, -1, false);
  assert.equal(everyone.label, "Maya paid back");
  assert.equal(everyone.amount, "€20.00");
  assert.equal(page$.paidLabel(snapshot, expense, 1, true).label, "Maya paid €20.00 back");
  assert.equal(page$.paidLabel(snapshot, expense, 0, true).label, "You paid €20.00 back");
  const paid = { ...expense, total: 2000, payers: [{ person: 0, amount: 2000 }] };
  assert.equal(page$.paidLabel(snapshot, paid, -1, false).label, "Maya paid");
  assert.equal(page$.paidLabel(snapshot, { ...paid, payers: [] }, 1, true).label, "€20.00");
});

await check("an expense goes out and comes back the same", async () => {
  const snapshot = await page$.decodeFragment(pack(replyable));
  const reply = page$.buildReply(snapshot, 1, {
    kind: "e", title: "Taxi <b>", amount: 2400, currency: 0, day: "2026-11-11", payer: 1, participants: [0, 1, 2]
  }, Date.UTC(2026, 10, 11, 20, 15));
  const payload = await page$.encodeReply(reply);
  const link = page$.replyLink(payload);
  assert.ok(link.startsWith("https://splt-app.com/b/#r."));
  assert.equal(page$.appReplyLink(payload), "splt://reply?d=" + payload);
  const back = await page$.decodeReply(payload);
  assert.equal(back.kind, "e");
  assert.equal(back.title, "Taxi <b>");
  assert.equal(back.group, "Lisbon trip");
  assert.equal(back.author, 1);
  assert.deepEqual(Array.from(back.participants), [0, 1, 2]);
  assert.equal(back.names.get(2), "Priya");
  assert.equal(page$.replyMoney(back), "€24.00");
  writeFileSync(join(here, "reply-fixture.txt"), link + "\n");
});

await check("a payment names who paid and who was paid", async () => {
  const snapshot = await page$.decodeFragment(pack(replyable));
  const reply = page$.buildReply(snapshot, 1, { kind: "p", amount: 1200, currency: 1, to: 0 }, Date.UTC(2026, 10, 11));
  const back = await page$.decodeReply(await page$.encodeReply(reply));
  assert.equal(back.kind, "p");
  assert.equal(back.from, 1);
  assert.equal(back.to, 0);
  assert.equal(page$.replyMoney(back), "JP¥1,200");
  assert.deepEqual(Array.from(back.names.keys()), [0, 1]);
});

await check("a short date stays on one line", () => {
  const now = new Date(2026, 11, 7);
  const day = page$.shortDay(new Date(Date.UTC(2026, 10, 7)), now);
  assert.ok(!/\s/.test(day.replace(/\u00A0/g, "")), "only no-break spaces");
  assert.equal(day.replace(/\u00A0/g, " "), "7 Nov");
});

await check("a short date names the year only when it isn't this one, as the app does", () => {
  const day = page$.shortDay(new Date(Date.UTC(2025, 10, 7)), new Date(2026, 11, 7));
  assert.ok(!/\s/.test(day.replace(/\u00A0/g, "")), "only no-break spaces");
  assert.equal(day.replace(/\u00A0/g, " "), "7 Nov 2025");
});

await check("reads the items of a receipt the app split by item", async () => {
  const snapshot = await page$.decodeFragment(fragmentOf("fixture-items.txt"));
  assert.equal(snapshot.reply, "Qm9vdHN0cmFwUmVwbHlDb2Rl");
  const items = snapshot.expenses[0].items;
  assert.deepEqual(Array.from(items, (item) => item.name), ["Bacalhau", "Vinho <i>", "Pastéis"]);
  assert.deepEqual(Array.from(items, (item) => item.amount), [3600, 4800, 1200]);
  assert.deepEqual(Array.from(items[0].people), [0, 1]);
  assert.equal(snapshot.expenses[1].items, undefined);
  // as in the app: someone in the expense can pick, the person who shared it and outsiders can't
  assert.equal(page$.canPick(snapshot, snapshot.expenses[0], 1), true);
  assert.equal(page$.canPick(snapshot, snapshot.expenses[0], 0), false);
  assert.equal(page$.canPick(snapshot, snapshot.expenses[1], 1), false);
  // Priya uses Splt, so she picks in the app; Zoë left the group
  assert.equal(snapshot.members[2].splt, true);
  assert.equal(page$.canPick(snapshot, snapshot.expenses[0], 2), false);
  assert.equal(page$.picksInApp(snapshot, snapshot.expenses[0], 2), true);
  assert.equal(page$.canPick(snapshot, snapshot.expenses[0], 3), false);
  assert.equal(page$.picksInApp(snapshot, snapshot.expenses[0], 3), false);
});

await check("picks go out and come back the same", async () => {
  const snapshot = await page$.decodeFragment(fragmentOf("fixture-items.txt"));
  const reply = page$.buildReply(snapshot, 1, { kind: "i", expense: 0, items: [0, 2] }, Date.UTC(2026, 10, 11, 21));
  const payload = await page$.encodeReply(reply);
  const back = await page$.decodeReply(payload);
  assert.equal(back.kind, "i");
  assert.equal(back.expense, 0);
  assert.deepEqual(Array.from(back.items), [0, 2]);
  assert.equal(back.title, "Dinner at Taberna");
  assert.deepEqual(Array.from(back.labels), ["Bacalhau", "Pastéis"]);
  assert.equal(page$.replyMoney(back), "€48.00");
  writeFileSync(join(here, "reply-items-fixture.txt"), page$.replyLink(payload) + "\n");
});

await check("refuses broken receipts and picks calmly", async () => {
  const small = await page$.decodeFragment(fragmentOf("fixture.txt"));
  assert.equal(small.expenses[0].items, undefined);
  const withExpenses = { ...valid, e: [["Lunch", "2026-11-01", 0, 1000, [[0, 1000]], [[0, 1000]]]] };
  assert.equal((await page$.decodeFragment(pack({ ...withExpenses, i: [[0, [["Soup", 1000, [0]]]]] }))).expenses[0].items.length, 1);
  const receipts = {
    "no expenses": { ...valid, i: [[0, [["Soup", 1000, [0]]]]] },
    "past the list": { ...withExpenses, i: [[1, [["Soup", 1000, [0]]]]] },
    "twice": { ...withExpenses, i: [[0, [["Soup", 1000, [0]]]], [0, [["Soup", 1000, [0]]]]] },
    "no items": { ...withExpenses, i: [[0, []]] },
    "nobody we know": { ...withExpenses, i: [[0, [["Soup", 1000, [9]]]]] },
    "blank name": { ...withExpenses, i: [[0, [[" ", 1000, [0]]]]] },
    "on Splt, nobody we know": { ...withExpenses, a: [7] },
    "on Splt, not a list": { ...withExpenses, a: 1 }
  };
  for (const [name, raw] of Object.entries(receipts)) assert.equal(await problem(pack(raw)), "broken", name);

  const good = { v: 1, r: token, g: "Flat", a: 1, t: 1794336000, u: [[1, "B"]], c: ["EUR", 2], m: 500, k: "i", x: 0, i: [0, 2] };
  assert.equal((await page$.decodeReply(pack(good))).items.length, 2);
  assert.equal((await page$.decodeReply(pack({ ...good, m: -300 }))).amount, -300);
  const picks = {
    "no items": { ...good, i: [] },
    "an item twice": { ...good, i: [1, 1] },
    "past the receipt": { ...good, i: [100] },
    "past the list": { ...good, x: 50 },
    "labels as text": { ...good, l: "Soup" }
  };
  for (const [name, raw] of Object.entries(picks)) {
    const kind = await page$.decodeReply(pack(raw)).then(() => "opened", (error) => error.kind);
    assert.equal(kind, "broken", name);
  }
});

await check("refuses broken and hostile replies calmly", async () => {
  const good = { v: 1, r: token, g: "Flat", a: 1, t: 1794336000, u: [[0, "A"], [1, "B"]], c: ["EUR", 2], m: 500, k: "p", f: 1, o: 0 };
  assert.equal((await page$.decodeReply(pack(good))).amount, 500);
  const cases = {
    "no code": { ...good, r: undefined },
    "zero": { ...good, m: 0 },
    "negative": { ...good, m: -5 },
    "fraction": { ...good, m: 5.5 },
    "paying yourself": { ...good, o: 1 },
    "odd kind": { ...good, k: "x" },
    "bad currency": { ...good, c: ["<b>", 2] },
    "huge digits": { ...good, c: ["EUR", 9] },
    "expense without people": { ...good, k: "e", n: "X", d: "2026-11-01", p: 0, w: [] },
    "expense twice for one person": { ...good, k: "e", n: "X", d: "2026-11-01", p: 0, w: [0, 0] },
    "expense on no day": { ...good, k: "e", n: "X", d: "2026-02-30", p: 0, w: [0] },
    "blank title": { ...good, k: "e", n: "  ", d: "2026-11-01", p: 0, w: [0] },
    "name as object": { ...good, u: [[0, { a: 1 }]] }
  };
  for (const [name, raw] of Object.entries(cases)) {
    const kind = await page$.decodeReply(pack(raw)).then(() => "opened", (error) => error.kind);
    assert.equal(kind, "broken", name);
  }
  assert.equal(await page$.decodeReply(pack({ ...good, v: 2 })).then(() => "opened", (error) => error.kind), "newer");
  assert.equal(await page$.decodeReply("x".repeat(5000)).then(() => "opened", (error) => error.kind), "broken");
});

// MARK: The invite page on each device

// Just enough of a page to draw the invite views and tap their buttons, so the checks see what a visitor sees.
class FakeNode {
  constructor(tag, text = "") {
    this.tagName = tag ? tag.toUpperCase() : "#text";
    this.children = [];
    this.attributes = {};
    this.listeners = {};
    this.style = {};
    this.dataset = {};
    this.className = "";
    this.own = text;
    const node = this;
    this.classList = {
      add: (name) => { node.className = (node.className + " " + name).trim(); },
      replace: (from, to) => { node.className = node.className.split(" ").map((name) => (name === from ? to : name)).join(" "); }
    };
  }
  appendChild(child) { this.children.push(child); return child; }
  setAttribute(key, value) { this.attributes[key] = String(value); }
  addEventListener(type, listener) { (this.listeners[type] ||= []).push(listener); }
  focus() {}
  get textContent() { return this.own + this.children.map((child) => child.textContent).join(""); }
  set textContent(value) { this.own = String(value); this.children = []; }
}
const nodesIn = (node) => [node, ...node.children.flatMap(nodesIn)];
const links = (root) => nodesIn(root).filter((node) => node.tagName === "A");
async function tap(node) {
  for (const listener of node.listeners.click || []) await listener({ preventDefault() {} });
}

const agents = {
  iPhone: ["Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1", 5],
  "Chrome on iPhone": ["Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0.6778.73 Mobile/15E148 Safari/604.1", 5],
  "iPad asking for phone pages": ["Mozilla/5.0 (iPad; CPU OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1", 5],
  "iPad asking for desktop pages": ["Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15", 5],
  "Safari on a Mac": ["Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15", 0],
  "Chrome on a Mac": ["Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", 0],
  "Firefox on a Mac": ["Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:133.0) Gecko/20100101 Firefox/133.0", undefined],
  "Windows with a touch screen": ["Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0", 10],
  "Linux": ["Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", 0],
  Android: ["Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36", 5],
  "no user agent": ["", 0]
};
const joinsOn = new Set(["iPhone", "Chrome on iPhone", "iPad asking for phone pages", "iPad asking for desktop pages"]);

// Draws a view as the browser named in `agents` would, then runs `then` on it in the same browser, and
// returns the page, its text and what was copied.
async function drawOn(agent, draw, then) {
  const [userAgent, maxTouchPoints] = agents[agent];
  const copied = [];
  sandbox.document = {
    createElement: (tag) => new FakeNode(tag),
    createElementNS: (_, tag) => new FakeNode(tag),
    createTextNode: (value) => new FakeNode(null, String(value))
  };
  sandbox.navigator = { userAgent, maxTouchPoints, clipboard: { writeText: async (value) => { copied.push(value); } } };
  sandbox.window = { location: { href: "https://splt-app.com/b/#invite" } };
  const root = new FakeNode("main");
  try {
    await draw(root);
    if (then) await then(root);
  } finally {
    // the other checks run without a page
    delete sandbox.document;
    delete sandbox.navigator;
    delete sandbox.window;
  }
  return { root, copied, text: root.textContent };
}
const noState = { show() {}, look() {}, joinAs() {}, getting() {}, got: null };
const appLinks = (root) => links(root).filter((link) => /^splt:/.test(link.href || ""));

await check("only an iPhone or iPad counts as able to open Splt, an iPad asking for desktop pages included", () => {
  for (const [name, [agent, touches]] of Object.entries(agents)) {
    assert.equal(page$.isIPhoneOrIPad(agent, touches), joinsOn.has(name), name);
  }
  assert.equal(page$.isIPhoneOrIPad(undefined, undefined), false);
});

const cannotJoin = "Joining needs an iPhone. There is no Splt app for Android or computers.";

await check("an invite on a computer or Android says joining needs an iPhone, with no button that can't open", async () => {
  const snapshot = await page$.decodeFragment(pack(joined));
  for (const agent of Object.keys(agents).filter((name) => !joinsOn.has(name))) {
    const { root, text } = await drawOn(agent, (main) => page$.drawJoin(main, snapshot, noState));
    assert.equal(appLinks(root).length, 0, `${agent} offers a splt:// link`);
    assert.ok(text.includes(cannotJoin), agent);
    assert.ok(text.includes("If you have an iPhone, open this invite on it to join."), agent);
    assert.ok(!text.includes("Get Splt") && !links(root).some((link) => /apple\.com/.test(link.href || "")), `${agent} offers the App Store`);
    assert.ok(links(root).some((link) => link.textContent === "See the Balances"), agent);
  }
});

await check("an invite on an iPhone or iPad joins in Splt", async () => {
  const snapshot = await page$.decodeFragment(pack(joined));
  for (const agent of joinsOn) {
    const { root, text } = await drawOn(agent, (main) => page$.drawJoin(main, snapshot, noState));
    assert.deepEqual(appLinks(root).map((link) => link.href), [page$.joinLink(snapshot.join, "B")], agent);
    assert.ok(!text.includes(cannotJoin), agent);
    // someone without Splt meets Get Splt first
    assert.deepEqual(links(root).map((link) => [link.className, link.textContent]), [["brand", "Splt"], ["primary", "Get Splt, free"], ["secondary", "Join in Splt"]], agent);
  }
});

await check("what joining needs is said once, by Get Splt on an invite, and never on a view that needs no app", async () => {
  const needs = "Joining needs an iPhone with iOS 26 or later, and iCloud.";
  const one = await page$.decodeFragment(pack(joined));
  const phone = await drawOn("iPhone", (main) => page$.drawJoin(main, one, noState));
  assert.equal(phone.text.split(needs).length, 2);
  const mac = await drawOn("Chrome on a Mac", (main) => page$.drawJoin(main, one, noState));
  assert.ok(!mac.text.includes("iOS 26"), "nothing to install there");
  assert.equal(script.split("iOS 26").length, 2, "no other view mentions it");
});

await check("invite views date their balances like the balance views", async () => {
  const one = await page$.decodeFragment(pack(joined));
  const group = await page$.decodeFragment(pack({ ...valid, k: ["https://www.icloud.com/share/0AbCdEfGh", [[1, joinID]]] }));
  for (const agent of ["iPhone", "Chrome on a Mac"]) {
    for (const [name, draw] of [
      ["invite for one", (main) => page$.drawJoin(main, one, noState)],
      ["group invite", (main) => page$.drawJoinPicker(main, group, noState)]
    ]) {
      const { text } = await drawOn(agent, draw);
      assert.ok(text.includes("A snapshot from "), `${name} on ${agent}`);
      assert.ok(text.includes("It won't change when the group does."), `${name} on ${agent}`);
    }
  }
});

// Runs the whole page on `raw` in the browser named in `agents`, so the checks tap from view to view as a
// visitor does. `focused` is the tag last given focus.
async function openPage(agent, raw, { clipboard = true, state = null, ...browser } = {}) {
  const [userAgent, maxTouchPoints] = agents[agent];
  const copied = [];
  const root = new FakeNode("main");
  const opened = { root, copied, focused: null, timers: [], listeners: {} };
  // the browser's history, one step per view
  const steps = [{ state }];
  let at = 0;
  const history = {
    get state() { return steps[at].state; },
    pushState(value) { steps.splice(at + 1, Infinity, { state: structuredClone(value) }); at += 1; },
    replaceState(value) { steps[at] = { state: structuredClone(value) }; },
    go(by) {
      if (!steps[at + by]) { opened.left = true; return; }
      at += by;
      opened.listeners.popstate({ state: steps[at].state });
    }
  };
  opened.history = history;
  const make = (tag) => {
    const node = new FakeNode(tag);
    node.focus = () => { opened.focused = node.tagName; };
    return node;
  };
  // the page only looks for its headings and its expense rows
  root.querySelector = (selector) => nodesIn(root).find((node) => (selector === "h1, h2" && /^H[12]$/.test(node.tagName))) || null;
  const context = {
    console, URL, Blob, TextDecoder, TextEncoder, DecompressionStream, CompressionStream, atob, btoa, Intl,
    document: {
      getElementById: () => root, createElement: make, createElementNS: (_, tag) => make(tag),
      createTextNode: (value) => new FakeNode(null, String(value)),
      hidden: false, addEventListener: (type, listener) => { opened.listeners[type] = listener; }
    },
    setTimeout: (run) => opened.timers.push(run),
    clearTimeout: (id) => { if (id) opened.timers[id - 1] = () => {}; },
    navigator: {
      userAgent, maxTouchPoints, languages: ["en-GB"],
      clipboard: { writeText: async (value) => { if (!clipboard) throw new Error("not allowed"); copied.push(value); } }
    },
    window: {
      history, location: { hash: "#" + (typeof raw === "string" ? raw : pack(raw)), href: "https://splt-app.com/b/" },
      addEventListener: (type, listener) => { opened.listeners[type] = listener; }, scrollTo() {},
      localStorage: { getItem: () => null, setItem() {}, removeItem() {} }
    },
    ...browser
  };
  opened.window = context.window;
  opened.document = context.document;
  opened.text = () => root.textContent;
  opened.tap = (label) => {
    const node = nodesIn(root).find((entry) => /^(A|BUTTON)$/.test(entry.tagName) && entry.textContent.startsWith(label));
    assert.ok(node, `no ${label} button on ${agent}`);
    return tap(node);
  };
  vm.runInNewContext(script, context);
  for (let turn = 0; turn < 500 && root.children.length === 0; turn++) await new Promise((resolve) => setTimeout(resolve, 2));
  assert.ok(root.children.length, "the page drew something");
  return opened;
}

const inviteShare = "https://www.icloud.com/share/0AbCdEfGh";
const newcomerLink = "splt://join?share=" + encodeURIComponent(inviteShare);
const joinNeeds = "Joining needs an iPhone with iOS 26 or later, and iCloud.";

// The join view for someone the group doesn't list: the way in, and nothing that says who they are.
function assertNewcomerView(opened, agent) {
  const text = opened.root.textContent;
  assert.ok(text.includes("A invited you to"), agent);
  assert.ok(nodesIn(opened.root).some((node) => node.tagName === "H1" && node.textContent === "Flat"), agent);
  for (const wrong of ["Which One Are You?", "You're ", "you owe", "owes you", "settled up", "€", "undefined", "null"]) {
    assert.ok(!text.includes(wrong), `"${wrong}" on ${agent}`);
  }
  const phone = joinsOn.has(agent);
  assert.deepEqual(appLinks(opened.root).map((link) => [link.textContent, link.href]), phone ? [["Join in Splt", newcomerLink]] : [], agent);
  assert.equal(text.includes("Get Splt"), phone, agent);
  assert.equal(text.includes("Get Splt, free"), phone, agent);
  assert.equal(text.includes(joinNeeds), phone, agent);
  assert.equal(text.includes("Just See the Balances"), phone, agent);
  assert.equal(text.includes(cannotJoin), !phone, agent);
  assert.equal(links(opened.root).some((link) => link.textContent === "See the Balances"), !phone, agent);
}

await check("a group invite with nobody waiting opens on the join view, and names nobody", async () => {
  for (const agent of Object.keys(agents)) {
    const opened = await openPage(agent, { ...valid, k: [inviteShare, []] });
    assertNewcomerView(opened, agent);
    assert.ok(!opened.root.textContent.includes("Back to the List"), `no list to go back to on ${agent}`);
    await opened.tap(joinsOn.has(agent) ? "Just See the Balances" : "See the Balances");
    assert.ok(opened.root.textContent.includes("A owes B"), `the whole group's balances on ${agent}`);
  }
});

await check("Join as Someone New opens the same join view, with a way back to the list", async () => {
  for (const agent of joinsOn) {
    const opened = await openPage(agent, { ...valid, k: [inviteShare, [[1, joinID]]] });
    assert.ok(opened.root.textContent.includes("Which One Are You?"), agent);
    assert.equal(appLinks(opened.root).length, 0, `the list only opens views on ${agent}`);
    await opened.tap("Join as Someone New");
    assertNewcomerView(opened, agent);
    assert.equal(opened.focused, "H1", "focus moves to the new view's heading");
    await opened.tap("Back to the List");
    assert.ok(opened.root.textContent.includes("Which One Are You?"), agent);
    // someone who is on the list after all is still joined as themselves
    await opened.tap("BB");
    assert.ok(opened.root.textContent.includes("You're B"), agent);
    assert.ok(opened.root.textContent.includes("Not You?"), agent);
    assert.deepEqual(appLinks(opened.root).map((link) => link.href), [newcomerLink + "&as=" + joinID + "&name=B"]);
    // and changing their mind leaves nothing of that person behind
    await opened.tap("Not You?");
    await opened.tap("Join as Someone New");
    assertNewcomerView(opened, agent);
  }
});

await check("Get Splt copies the group's own join link for someone new, with no id or name", async () => {
  for (const seats of [[], [[1, joinID]]]) {
    const opened = await openPage("iPhone", { ...valid, k: [inviteShare, seats] });
    if (seats.length) await opened.tap("Join as Someone New");
    await opened.tap("Get Splt, free");
    assert.deepEqual(opened.copied, [newcomerLink]);
    assert.match(opened.window.location.href, /^https:\/\/apps\.apple\.com\//);
  }
});

await check("Get Splt copies the picked person's own join link, which keeps their name through the install", async () => {
  const share = "https://www.icloud.com/share/0AbCdEfGh";
  const otherID = "1A2B3C4D-5E6F-4A7B-8C9D-0E1F2A3B4C5D";
  const raw = { ...valid, m: [["A", 0, 0], ["B", 1, 0], ["Hana Sato & Co", 2, 0]], k: [share, [[1, joinID], [2, otherID]]] };
  const snapshot = await page$.decodeFragment(pack(raw));
  // picking a name from the group's list, as state.joinAs does
  snapshot.join = { url: snapshot.groupJoin.url, person: 2, id: otherID };
  const getSplt = (root) => links(root).find((link) => link.textContent === "Get Splt, free");
  let went, store;
  const { copied } = await drawOn("iPhone", (main) => page$.drawJoin(main, snapshot, noState), async (root) => {
    store = getSplt(root).href;
    await tap(getSplt(root));
    went = sandbox.window.location.href;
  });
  assert.equal(went, store, "goes on to get Splt");
  assert.deepEqual(copied, [page$.joinLink(snapshot.join, "Hana Sato & Co")]);
  // read the way JoinInvite(url:) reads a splt://join link: the share, who it's for and their name
  const link = new URL(copied[0]);
  assert.equal(link.protocol, "splt:");
  assert.equal(link.host, "join");
  assert.equal(link.searchParams.get("share"), share);
  assert.equal(link.searchParams.get("as"), otherID);
  assert.equal(link.searchParams.get("name"), "Hana Sato & Co");
  // an invite made for one person copies the same link its Join button opens
  const one = await page$.decodeFragment(pack(joined));
  const single = await drawOn("iPhone", (main) => page$.drawJoin(main, one, noState), (root) => tap(getSplt(root)));
  assert.deepEqual(single.copied, [page$.joinLink(one.join, "B")]);
  // a friend already on Splt has no id in the link, so what is copied and opened names nobody
  const friend = await page$.decodeFragment(pack({ ...valid, j: [share, 1, "00000000-0000-0000-0000-000000000000"] }));
  const plain = "splt://join?share=" + encodeURIComponent(share);
  const onSplt = await drawOn("iPhone", (main) => page$.drawJoin(main, friend, noState), (root) => tap(getSplt(root)));
  assert.deepEqual(onSplt.copied, [plain]);
  assert.deepEqual(appLinks(onSplt.root).map((link) => link.href), [plain]);
});

await check("an invite's list keeps names readable: words wrap, and each currency has its own line", async () => {
  const raw = { ...valid, c: [["EUR", 2], ["USD", 2]], m: [["A", 0, 0], ["B", 1, 0], ["C", 2, 0]],
    x: [[1, 0, 5000, 0], [1, 2, 250, 0], [1, 0, 1234567, 1], [0, 2, 700, 0], [0, 2, 800, 1]], k: [inviteShare, [[1, joinID], [2, joinID]]] };
  const snapshot = await page$.decodeFragment(pack(raw));
  const { root } = await drawOn("iPhone", (main) => page$.drawJoinPicker(main, snapshot, noState));
  const sides = nodesIn(root).filter((node) => node.className === "side")
    .map((side) => side.children.map((line) => [line.className, line.textContent]));
  assert.deepEqual(sides, [
    [["amt owe", "€52.50"], ["amt owe", "US$12,345.67"], ["dir", "you owe"]],
    [["amt owed", "€9.50"], ["amt owed", "US$8.00"], ["dir", "you're owed"]]
  ]);
  const css = readFileSync(join(here, "..", "balance.css"), "utf8");
  const rule = (name) => css.match(new RegExp(`^\\.${name} \\{([^}]*)\\}`, "m"))[1];
  for (const name of ["amt", "dir"]) assert.ok(!rule(name).includes("nowrap"), `.${name} can't wrap`);
  assert.match(rule("side"), /max-width: \d+%/);
  assert.match(rule("side"), /min-width: min-content/, "a figure is never cut or split while it fits");
});

await check("a browser too old to read a link says so instead of staying blank", async () => {
  // FakeNode has no replaceChildren either, as in those browsers
  const opened = await openPage("Android", valid, { DecompressionStream: undefined });
  assert.ok(opened.root.textContent.includes("This browser can't read the link."));
  const code = script.replace(/^\s*\/\/.*$/gm, "");
  assert.ok(!/replaceChildren|\?\?|\?\.[A-Za-z[(]|\|\|=|\/[^/\n]*\\p\{[^/\n]*\/u/.test(code), "the script uses something they can't run");
});

// MARK: Invites with a reply code, for people who can't join

const cannotJoinOn = Object.keys(agents).filter((name) => !joinsOn.has(name));
const fieldsIn = (root) => nodesIn(root).filter((node) => node.tagName === "INPUT");
const submit = async (root) => {
  for (const listener of nodesIn(root).find((node) => node.tagName === "FORM").listeners.submit) await listener({ preventDefault() {} });
};
// Maya shared it, Leo owes her, and Priya is in the group and already on Splt.
const inviteOne = { ...replyable, j: [inviteShare, 1, joinID] };
const inviteAll = { ...replyable, k: [inviteShare, [[1, joinID]]] };

async function sendExpense(opened, author) {
  await opened.tap("Add Expense");
  const [title, amount] = fieldsIn(opened.root);
  title.value = "Taxi";
  amount.value = "24.00";
  nodesIn(opened.root).find((node) => node.tagName === "SELECT").value = "0"; // euros
  const payer = nodesIn(opened.root).filter((node) => node.tagName === "SELECT").at(-1);
  payer.value = String(author);
  await submit(opened.root);
  const link = nodesIn(opened.root).find((node) => node.className === "linkbox")?.textContent;
  assert.ok(link, "no link was made: " + opened.text());
  return page$.decodeReply(link.split("#r.")[1]);
}

await check("someone who can't join sends an expense back from an invite made for them", async () => {
  for (const agent of cannotJoinOn) {
    const opened = await openPage(agent, inviteOne);
    assert.ok(opened.text().includes(cannotJoin), agent);
    assert.ok(opened.text().includes("send Maya an expense or a payment to add."), agent);
    await opened.tap("See Balances and Send Expenses");
    assert.ok(opened.text().includes("You owe") && opened.text().includes("€84.20"), agent);
    assert.ok(opened.text().includes("Record Payment"), agent);
    assert.ok(!opened.text().includes("Join") && links(opened.root).every((link) => link.className === "brand"), `${agent} is offered a way in that can't work`);
    const reply = await sendExpense(opened, 1);
    assert.deepEqual([reply.kind, reply.author, reply.payer, reply.amount, reply.title], ["e", 1, 1, 2400, "Taxi"], agent);
  }
});

await check("anyone in the group sends an expense back from the group's invite, also when it isn't waiting for them", async () => {
  for (const [name, person] of [["LLeo", 1], ["PPriya", 2]]) {
    const opened = await openPage("Android", inviteAll);
    assert.ok(opened.text().includes(cannotJoin));
    assert.ok(!opened.text().includes("Join as Someone New"));
    await opened.tap(name);
    assert.equal((await sendExpense(opened, person)).author, person);
  }
  // with nobody waiting too, by way of the whole group's balances
  const opened = await openPage("Android", { ...replyable, k: [inviteShare, []] });
  await opened.tap("See the Balances");
  assert.ok(opened.text().includes("Pick your name to send an expense or a payment"));
  await opened.tap("Which One Are You?");
  await opened.tap("LLeo");
  assert.equal((await sendExpense(opened, 1)).author, 1);
});

await check("someone the invite doesn't list is told how to get on it, not offered a form that can't work", async () => {
  const ask = "ask Maya to add you by name and send you a new link.";
  for (const raw of [inviteAll, { ...replyable, k: [inviteShare, []] }]) {
    const opened = await openPage("Android", raw);
    assert.ok(opened.text().includes(ask));
    await opened.tap(raw === inviteAll ? "Show Everyone Instead" : "See the Balances");
    assert.ok(opened.text().includes("Leo owes Maya"));
    assert.ok(!opened.text().includes("Add Expense"));
  }
  // and an invite from before the reply code promises nothing
  const old = await openPage("Android", { ...replyable, r: undefined, k: [inviteShare, [[1, joinID]]] });
  assert.ok(old.text().includes("You can still see the balances here."));
  assert.ok(!old.text().includes("expense or a payment"));
  await old.tap("LLeo");
  assert.ok(!old.text().includes("Add Expense"));
});

// MARK: Getting in on an iPhone

await check("the balances of an invite lead back to Join, and Get Splt there copies the invite", async () => {
  const asLeo = newcomerLink + "&as=" + joinID + "&name=Leo";
  const paths = [
    [inviteOne, ["Just See the Balances"], asLeo],
    [inviteOne, ["Just See the Balances", "Everyone in the Group"], asLeo],
    [inviteAll, ["LLeo", "Just See the Balances"], asLeo],
    [inviteAll, ["Just See the Balances", "LLeo"], asLeo],
    // Priya isn't waiting, and nobody is picked yet: Splt asks who is joining
    [inviteAll, ["Just See the Balances", "PPriya"], newcomerLink],
    [inviteAll, ["Just See the Balances", "Show Everyone Instead"], newcomerLink],
    [{ ...replyable, k: [inviteShare, []] }, ["Just See the Balances"], newcomerLink]
  ];
  for (const [raw, taps, link] of paths) {
    const opened = await openPage("iPhone", raw);
    for (const label of taps) await opened.tap(label);
    await opened.tap("Get Splt");
    assert.deepEqual(opened.copied, [link], taps.join(", "));
    assert.ok(opened.text().includes("Invite copied."), taps.join(", "));
    assert.match(opened.window.location.href, /^https:\/\/apps\.apple\.com\//);
    // a row with a chevron goes forward, and only an underlined line goes back
    for (const row of nodesIn(opened.root).filter((node) => node.tagName === "BUTTON" && /^row\b/.test(node.className))) {
      assert.ok(!row.textContent.includes("Back"), `a row says "${row.textContent}"`);
    }
    await opened.tap("Join This Group");
    assert.ok(opened.text().includes("Maya invited you to"), taps.join(", "));
  }
  // a balance link has nothing to copy or join
  const plain = await openPage("iPhone", replyable);
  await plain.tap("LLeo");
  assert.ok(!plain.text().includes("Join This Group"));
  assert.equal(links(plain.root).find((link) => link.textContent === "Get Splt").listeners.click, undefined);
});

await check("Get Splt says what to do next, and that the invite is copied only when it is", async () => {
  const good = await openPage("iPhone", inviteOne);
  assert.ok(!good.text().includes("Invite copied"));
  await good.tap("Get Splt, free");
  assert.ok(good.text().includes("Invite copied. Once Splt is installed, open it and tap Paste, or tap the invite again to join."));
  const bad = await openPage("iPhone", inviteOne, { clipboard: false });
  await bad.tap("Get Splt, free");
  assert.ok(bad.text().includes("The invite wasn't copied. Once Splt is installed, tap the invite again to join."));
  assert.ok(!bad.text().includes("Invite copied") && !bad.text().includes("Getting Splt copies"));
  assert.match(bad.window.location.href, /^https:\/\/apps\.apple\.com\//, "still goes on to the App Store");
  // coming back from the App Store reloads the page, which keeps saying so
  const again = await openPage("iPhone", inviteOne, { state: bad.history.state });
  assert.ok(again.text().includes("The invite wasn't copied."));
});

await check("help comes up when Join in Splt opens nothing, and not when Splt opened", async () => {
  const stuck = await openPage("iPhone", inviteOne);
  await stuck.tap("Join in Splt");
  assert.ok(!stuck.text().includes("Didn't open?"));
  stuck.timers.forEach((run) => run());
  assert.ok(stuck.text().includes("Didn't open? If you don't have Splt yet, tap Get Splt, free."));
  const went = await openPage("iPhone", inviteOne);
  await went.tap("Join in Splt");
  went.document.hidden = true;
  went.listeners.visibilitychange();
  went.document.hidden = false;
  went.timers.forEach((run) => run());
  assert.ok(!went.text().includes("Didn't open?"));
});

// MARK: Picking items

// Maya shared it. Leo paid for part of dinner but is on no item, and Priya is on one.
const receipt = {
  ...replyable,
  e: [["Dinner", "2026-11-08", 0, 5000, [[0, 3000], [1, 2000]], [[0, 2000], [2, 3000]]]],
  i: [[0, [["Soup", 2000, [0]], ["Fish", 3000, [2]]]]]
};
const linkIn = (opened) => (nodesIn(opened.root).find((node) => node.className === "linkbox") || { textContent: "" }).textContent;

await check("someone who paid but is on no item can pick, as in the app", async () => {
  const snapshot = await page$.decodeFragment(pack(receipt));
  assert.equal(page$.canPick(snapshot, snapshot.expenses[0], 1), true);
  // on Splt, the same person picks in the app
  const onSplt = await page$.decodeFragment(pack({ ...receipt, a: [1] }));
  assert.equal(page$.canPick(onSplt, onSplt.expenses[0], 1), false);
  assert.equal(page$.picksInApp(onSplt, onSplt.expenses[0], 1), true);
  // someone who neither paid nor shares it can't
  const without = await page$.decodeFragment(pack({ ...receipt, e: [["Dinner", "2026-11-08", 0, 5000, [[0, 5000]], [[0, 2000], [2, 3000]]]] }));
  assert.equal(page$.canPick(without, without.expenses[0], 1), false);
  // and it works from the balances to the finished link
  const opened = await openPage("Android", receipt);
  await opened.tap("LLeo");
  await opened.tap("Dinner");
  fieldsIn(opened.root)[1].checked = true;
  await submit(opened.root);
  const reply = await page$.decodeReply(linkIn(opened).split("#r.")[1]);
  assert.deepEqual([reply.author, reply.expense, Array.from(reply.items), reply.amount], [1, 0, [1], 3000]);
});

// Text that deflate can't shrink much, the same on every run
let noiseSeed = 7;
const noise = (count) => Array.from({ length: count }, () => {
  noiseSeed = (Math.imul(noiseSeed, 1103515245) + 12345) >>> 0;
  return "abcdefghijklmnopqrstuvwxyz0123456789"[Math.floor((noiseSeed / 4294967296) * 36)];
}).join("");

await check("a link sent back is never longer than the app reads", async () => {
  const items = Array.from({ length: 100 }, () => [noise(60), 100, [0]]);
  const many = { ...receipt, e: [["Shopping", "2026-11-08", 0, 10000, [[0, 10000]], [[0, 9900], [1, 100]]]], i: [[0, items]] };
  // every item of a long receipt: the names stay out of the link, and the picks all go
  const opened = await openPage("Android", many);
  await opened.tap("LLeo");
  await opened.tap("MShopping");
  for (const box of fieldsIn(opened.root)) box.checked = true;
  await submit(opened.root);
  const payload = linkIn(opened).split("#r.")[1];
  assert.ok(payload, "no link was made: " + opened.text().slice(-120));
  assert.ok(payload.length <= 4000, `${payload.length} characters`);
  const reply = await page$.decodeReply(payload);
  assert.deepEqual([reply.items.length, reply.labels.length, reply.amount], [100, 0, 10000]);
  // and the page shows what the link carries, so not the names it left out
  assert.ok(opened.text().includes("You picked 100 items"));
  assert.ok(!opened.text().includes(items[0][0]), "names an item the link doesn't");
  // a short one keeps its names
  const few = await page$.decodeFragment(pack(many));
  const short = await page$.packReply(page$.buildReply(few, 1, { kind: "i", expense: 0, items: [0, 1] }, Date.UTC(2026, 10, 11)));
  assert.equal((await page$.decodeReply(short)).labels.length, 2);
  const two = await openPage("Android", many);
  await two.tap("LLeo");
  await two.tap("MShopping");
  for (const box of fieldsIn(two.root).slice(0, 2)) box.checked = true;
  await submit(two.root);
  assert.ok(two.text().includes(items[0][0]) && two.text().includes(items[1][0]));
  // an expense between very many people can't be made shorter, so the page says so and makes no link
  const crowd = { ...replyable, m: [["Maya", 0, 0], ["Leo", 5, 0], ...Array.from({ length: 200 }, () => [noise(40), 1, 0])] };
  const full = await openPage("Android", crowd);
  await full.tap("LLeo");
  await full.tap("Add Expense");
  const [title, amount] = fieldsIn(full.root);
  title.value = "Bus";
  amount.value = "500";
  const [currency, payer] = nodesIn(full.root).filter((node) => node.tagName === "SELECT");
  currency.value = "0";
  payer.value = "1";
  await submit(full.root);
  assert.equal(linkIn(full), "", "a link the app refuses");
  assert.ok(full.text().includes("This is too long to send as a link."));
  assert.ok(!nodesIn(full.root).find((node) => node.textContent === "Make the Link").disabled, "it can be changed and tried again");
});

await check("a year below 100 asks for the date, and doesn't blame the browser", async () => {
  for (const day of ["0024-11-01", "0000-01-01", "0099-12-31", "2026-02-30", ""]) {
    const opened = await openPage("Android", replyable);
    await opened.tap("LLeo");
    await opened.tap("Add Expense");
    const [title, amount, date] = fieldsIn(opened.root);
    title.value = "Taxi";
    amount.value = "24.00";
    date.value = day;
    nodesIn(opened.root).find((node) => node.tagName === "SELECT").value = "0";
    await submit(opened.root);
    assert.ok(opened.text().includes("Pick the date it was paid."), `${day || "no date"}: ${opened.text().slice(-120)}`);
  }
});

// MARK: Names

await check("a sender who never chose a name is never called You", async () => {
  const unnamed = { ...replyable, m: [["You", 0, 0], ["Leo", 5, 0], ["Priya", 10, 0]], x: [[1, 0, 8420, 0], [0, 2, 500, 0]],
    e: [["Lunch", "2026-11-01", 0, 1000, [[0, 1000]], [[0, 500], [1, 500]]]] };
  const wrong = /You invited|by You\b|[Oo]we You\b|You owes|You pays?\b|pays You\b|You paid|You uses|You shared|You checks|You sent|send You\b|ask You\b|YYou/;
  const seen = async (agent, raw, taps) => {
    const opened = await openPage(agent, raw);
    assert.ok(!wrong.test(opened.text()), opened.text());
    for (const label of taps) {
      await opened.tap(label);
      assert.ok(!wrong.test(opened.text()), `${label}: ${opened.text()}`);
    }
    return opened;
  };
  const one = { ...unnamed, j: [inviteShare, 1, joinID] };
  const all = { ...unnamed, k: [inviteShare, [[1, joinID], [2, joinID]]] };
  for (const agent of ["iPhone", "Android"]) {
    const phone = agent === "iPhone";
    const opened = await seen(agent, one, [phone ? "Just See the Balances" : "See Balances and Send Expenses", "Everyone in the Group"]);
    assert.ok(opened.text().includes("Leo owes the sender") && opened.text().includes("The sender owes Priya"));
    await seen(agent, all, phone ? ["LLeo", "Just See the Balances", "Add Expense"] : ["LLeo", "Add Expense"]);
    await seen(agent, { ...unnamed, k: [inviteShare, []] }, []);
  }
  const join$ = await seen("iPhone", one, []);
  assert.ok(join$.text().includes("You're invited to") && join$.text().includes("Added to the group") && join$.text().includes("you owe the sender"));
  // a payment back to them, made and read
  const snapshot = await page$.decodeFragment(pack(unnamed));
  const reply = page$.validateReply(page$.buildReply(snapshot, 1, { kind: "p", amount: 500, currency: 0, to: 0 }, Date.UTC(2026, 10, 11)));
  assert.deepEqual(Array.from(reply.names, (pair) => pair.join(" ")), ["0 Someone", "1 Leo"]);
  // only the sender: anyone else is called what the group calls them
  assert.equal((await page$.decodeFragment(pack({ ...unnamed, s: 1 }))).members[0].name, "You");
});

await check("a one-to-one invite or balance link isn't called by anyone's name", async () => {
  const pair = { ...replyable, m: [["Maya", 0, 0], ["Leo", 5, 0]], j: [inviteShare, 1, joinID] };
  const titles = (opened) => nodesIn(opened.root).filter((node) => node.tagName === "H1").map((node) => node.textContent);
  // named after the sender, after the friend, after nobody, and with a name the app clipped
  const long = "x".repeat(50);
  for (const raw of [
    { ...pair, n: "Maya" }, { ...pair, n: "Leo" }, { ...pair, n: "Splt", m: [["You", 0, 0], ["Leo", 5, 0]] },
    { ...pair, n: long, m: [["x".repeat(39) + "…", 0, 0], ["Leo", 5, 0]] },
    { ...pair, n: "Maya", j: undefined, k: [inviteShare, [[1, joinID]]] }
  ]) {
    for (const agent of ["iPhone", "Android"]) {
      const opened = await openPage(agent, raw);
      assert.deepEqual(titles(opened), ["Split costs together"], raw.n);
      if (raw.k) continue;
      await opened.tap(agent === "iPhone" ? "Just See the Balances" : "See Balances and Send Expenses");
      assert.deepEqual(titles(opened), ["Shared expenses"], raw.n);
      await opened.tap("Add Expense");
      assert.ok(!opened.text().includes("For " + raw.n + "."), raw.n);
    }
  }
  // three people are a group, also when it's named after whoever sent the invite
  const three = { ...inviteOne, n: "Maya" };
  assert.deepEqual(titles(await openPage("iPhone", three)), ["Maya"]);
  assert.equal((await page$.decodeFragment(pack(three))).direct, false);
  // with someone who left, the two still there are one-to-one
  assert.equal((await page$.decodeFragment(pack({ ...three, m: [["Maya", 0, 0], ["Leo", 5, 0], ["Priya", 10, 0, 1]] }))).direct, true);
  // a balance link is one too, from any version of the app: named after the sender, the friend or nobody
  for (const raw of [
    { ...pair, n: "Maya" }, { ...pair, n: "Leo" }, { ...pair, n: "Splt", m: [["You", 0, 0], ["Leo", 5, 0]] },
    // typed with two spaces, which the app takes out of the title only
    { ...pair, n: "Maya Chen", m: [["Maya  Chen", 0, 0], ["Leo", 5, 0]] }
  ]) {
    const opened = await openPage("Android", { ...raw, j: undefined });
    assert.deepEqual(titles(opened), ["Shared expenses"], raw.n);
    await opened.tap("LLeo");
    await opened.tap("Add Expense");
    assert.ok(!opened.text().includes("For " + raw.n + "."), raw.n);
  }
  // a real group keeps its name, in an invite and in a balance link
  assert.deepEqual(titles(await openPage("iPhone", inviteOne)), ["Lisbon trip"]);
  for (const raw of [{ ...pair, n: "Flat" }, { ...pair, n: "Flat", j: undefined }, { ...three, j: undefined }]) {
    assert.equal((await page$.decodeFragment(pack(raw))).direct, false, raw.n);
  }
});

await check("a reply to a one-to-one link isn't called by anyone's name", async () => {
  const pair = { ...replyable, n: "Maya", m: [["Maya", 0, 0], ["Leo", 5, 0]] };
  const inputs = [
    { kind: "p", amount: 500, currency: 0, to: 0 },
    { kind: "e", title: "Taxi", amount: 500, currency: 0, day: "2026-11-01", payer: 1, participants: [0, 1] }
  ];
  const titles = (opened) => nodesIn(opened.root).filter((node) => node.tagName === "H1").map((node) => node.textContent);
  for (const raw of [pair, { ...pair, j: [inviteShare, 1, joinID] }]) {
    const snapshot = await page$.decodeFragment(pack(raw));
    for (const input of inputs) {
      const reply = page$.buildReply(snapshot, 1, input, Date.UTC(2026, 10, 11));
      assert.equal(reply.g, "Shared expenses");
      assert.deepEqual(titles(await openPage("iPhone", "r." + pack(reply))), ["Shared expenses"]);
    }
  }
  const items = { ...pair, e: [["Dinner", "2026-11-08", 0, 5000, [[0, 5000]], [[0, 2000], [1, 3000]]]], i: [[0, [["Soup", 2000, [0]], ["Fish", 3000, [1]]]]] };
  const picks = page$.buildReply(await page$.decodeFragment(pack(items)), 1, { kind: "i", expense: 0, items: [1] }, Date.UTC(2026, 10, 11));
  assert.equal(picks.g, "Shared expenses");
  // one sent before this still opens, called what it was then
  const old = { ...page$.buildReply(await page$.decodeFragment(pack(pair)), 1, inputs[0], Date.UTC(2026, 10, 11)), g: "Maya" };
  assert.deepEqual(titles(await openPage("iPhone", "r." + pack(old))), ["Maya"]);
  // and a group's reply says the group
  const group = page$.buildReply(await page$.decodeFragment(pack(replyable)), 1, inputs[0], Date.UTC(2026, 10, 11));
  assert.equal(group.g, "Lisbon trip");
});

// MARK: Who paid, and who is settled up

// Maya, Leo and Priya pay for things together, and Priya's own side is even
const together = {
  ...replyable, r: undefined,
  x: [[1, 0, 1000, 0]],
  e: [
    ["Boat", "2026-11-08", 0, 6000, [[0, 3000], [1, 3000]], [[0, 2000], [1, 2000], [2, 2000]]],
    ["House", "2026-11-07", 0, 9000, [[0, 4000], [1, 3000], [2, 2000]], [[0, 3000], [1, 3000], [2, 3000]]],
    ["Lunch", "2026-11-06", 0, 3000, [[1, 3000]], [[0, 1000], [1, 1000], [2, 1000]]]
  ]
};
const payersIn = (opened, title) => {
  const row = nodesIn(opened.root).find((node) => /\brow\b/.test(node.className) && node.textContent.includes(title) && node.children.length > 1);
  const mark = row.children[0];
  return { mark, dots: mark.className === "payers" ? mark.children.map((dot) => dot.className) : [mark.className], text: row.textContent };
};

await check("an expense with two payers names both, you first, and three or more are counted", async () => {
  const snapshot = await page$.decodeFragment(pack(together));
  const label = (place, me, withAmount) => page$.paidLabel(snapshot, snapshot.expenses[place], me, withAmount).label;
  assert.equal(label(0, -1, false), "Maya and Leo paid");
  assert.equal(label(0, 2, true), "Maya and Leo paid €60.00");
  assert.equal(label(0, 0, true), "You and Leo paid €60.00");
  assert.equal(label(0, 1, true), "You and Maya paid €60.00", "you come first");
  assert.equal(label(1, 0, false), "3 people paid");
  assert.equal(label(2, 1, false), "You paid");
  // whoever sent the link without choosing a name
  const unnamed = await page$.decodeFragment(pack({ ...together, m: [["You", 0, 0], ["Leo", 5, 0], ["Priya", 10, 0]] }));
  assert.equal(page$.paidLabel(unnamed, unnamed.expenses[0], -1, false).label, "The sender and Leo paid");
  const refund = { ...snapshot.expenses[0], total: -6000 };
  assert.equal(page$.paidLabel(snapshot, refund, -1, false).label, "Maya and Leo paid back");
});

await check("an expense's row shows everyone who paid, up to three, in both lists", async () => {
  const opened = await openPage("Android", together);
  await opened.tap("PPriya");
  for (const view of ["Priya's", "everyone's"]) {
    assert.deepEqual(payersIn(opened, "Boat").dots, ["p0", "p5"], `two payers in ${view} list`);
    assert.deepEqual(payersIn(opened, "House").dots, ["p0", "p5", "p10"], `three payers in ${view} list`);
    assert.deepEqual(payersIn(opened, "Lunch").dots, ["av p5 s r"], `one payer in ${view} list keeps their disc`);
    if (view === "Priya's") await opened.tap("Everyone in the Group");
  }
});

await check("All settled up is only for a group where nobody owes", async () => {
  const some = await openPage("Android", together);
  await some.tap("PPriya");
  assert.ok(some.text().includes("You're settled up") && !some.text().includes("All settled up"), "Leo still owes Maya");
  const none = await openPage("Android", { ...together, x: [] });
  await none.tap("PPriya");
  assert.ok(none.text().includes("All settled up"));
  await none.tap("Everyone in the Group");
  assert.ok(none.text().includes("Who owes whom") && none.text().includes("All settled up"));
});

// MARK: Going back

await check("Back goes to the view before, and keeps what was typed", async () => {
  const opened = await openPage("Android", replyable);
  await opened.tap("LLeo");
  await opened.tap("Add Expense");
  fieldsIn(opened.root)[0].value = "Half a taxi";
  opened.history.go(-1);
  assert.ok(opened.text().includes("€84.20"), "the balances, not another page");
  await opened.tap("Add Expense");
  assert.equal(fieldsIn(opened.root)[0].value, "Half a taxi");
  // Cancel drops it, and so does sending it
  await opened.tap("Cancel");
  assert.ok(opened.text().includes("€84.20"));
  await sendExpense(opened, 1);
  opened.history.go(-1);
  assert.equal(fieldsIn(opened.root)[0].value, "Taxi", "Back from the finished link edits it");
  assert.ok(!nodesIn(opened.root).find((node) => node.textContent === "Make the Link").disabled);
  await submit(opened.root);
  await opened.tap("Back to the Balances");
  assert.ok(opened.text().includes("€84.20"));
  await opened.tap("Add Expense");
  assert.ok(!fieldsIn(opened.root)[0].value, "the next one starts empty");
  opened.history.go(-1);
  opened.history.go(-1);
  assert.ok(opened.text().includes("Which One Are You?"));
  opened.history.go(-1);
  assert.ok(opened.left, "Back from the first view leaves the page");
});

await check("the way back from everyone is a plain line, and the way forward is a row", async () => {
  const opened = await openPage("Android", replyable);
  await opened.tap("LLeo");
  await opened.tap("Everyone in the Group");
  const back = nodesIn(opened.root).find((node) => node.tagName === "BUTTON" && node.textContent === "Back to Leo");
  assert.equal(back.className, "link quiet");
  await opened.tap("Back to Leo");
  assert.ok(opened.text().includes("€84.20"));
});

await check("Back undoes picking yourself on a group invite, and a step from elsewhere is ignored", async () => {
  const opened = await openPage("iPhone", inviteAll);
  await opened.tap("LLeo");
  assert.ok(opened.text().includes("You're Leo"));
  opened.history.go(-1);
  assert.ok(opened.text().includes("Which One Are You?"));
  await opened.tap("Join as Someone New");
  assert.deepEqual(appLinks(opened.root).map((link) => link.href), [newcomerLink]);
  for (const state of [{ key: "other" }, { ...opened.history.state, seat: 9 }, { ...opened.history.state, view: "x" }, "text"]) {
    const fresh = await openPage("iPhone", inviteAll, { state });
    assert.ok(fresh.text().includes("Which One Are You?"), JSON.stringify(state));
  }
});

await check("a link that doesn't open mentions invites", async () => {
  for (const raw of ["", "AAAA"]) assert.match((await openPage("iPhone", raw)).text(), /[Ii]nvite/);
});

await check("every view starts with the Splt name, which leads to the website and says nothing about the link", async () => {
  const seen = async (raw, taps = [], agent = "iPhone") => {
    const opened = await openPage(agent, raw);
    for (const label of taps) await opened.tap(label);
    const [home, ...others] = links(opened.root).filter((link) => link.className === "brand");
    const place = taps.join(", ") || JSON.stringify(raw).slice(0, 20);
    assert.ok(home && !others.length, `${place} has no Splt name, or several`);
    assert.deepEqual([home.href, home.rel, home.textContent], ["https://splt-app.com/", "noopener noreferrer", "Splt"], place);
    assert.equal(home.listeners.click, undefined, place);
    return opened;
  };
  for (const raw of ["", "AAAA", inviteOne, inviteAll, replyable]) await seen(raw);
  for (const taps of [["LLeo"], ["LLeo", "Add Expense"], ["LLeo", "Record Payment"], ["Show Everyone Instead"]]) await seen(replyable, taps);
  assert.match(page, /<meta name="referrer" content="no-referrer">/);
  assert.match(page.match(/<noscript>.*<\/noscript>/)[0], /<a class="brand" href="https:\/\/splt-app\.com\/" rel="noopener noreferrer"/);
});

await check("names from the app are written as the app writes them, and errors aren't red", async () => {
  for (const name of ["Which One Are You?", "This Link Doesn't Open", "Add Expense", "Record Payment", "Pick Your Items"]) {
    assert.ok(script.includes(`"${name}"`), `the page doesn't say "${name}"`);
    assert.ok(!script.includes(`"${name[0] + name.slice(1).toLowerCase()}"`), `the page also says "${name}" in sentence case`);
  }
  assert.ok((await openPage("iPhone", "AAAA")).text().includes("This Link Doesn't Open"));
  // the page's own rows you tap are written the same way
  assert.ok(script.includes('"Everyone in the Group"') && script.includes('"Show All " + snapshot.expenses.length + " Expenses"'));
  const css = readFileSync(join(here, "..", "balance.css"), "utf8");
  assert.ok(!/\.error \{[^}]*--owe/.test(css) && /el\("p", "foot error"\)/.test(script), "an error is grey, like the rest of the small text");
});

await check("a reply opened away from an iPhone or iPad has no button that can't open", async () => {
  const payload = readFileSync(join(here, "reply-fixture.txt"), "utf8").trim().split("#r.")[1];
  const reply = await page$.decodeReply(payload);
  const mac = await drawOn("Chrome on a Mac", (main) => page$.drawReply(main, reply, payload));
  assert.equal(appLinks(mac.root).length, 0);
  assert.ok(mac.text.includes("Open this link on the iPhone that shared the balances."));
  assert.ok(!mac.text.includes("Get Splt"));
  const phone = await drawOn("iPhone", (main) => page$.drawReply(main, reply, payload));
  assert.deepEqual(appLinks(phone.root).map((link) => link.href), [page$.appReplyLink(payload)]);
});

console.log(`\nfixture link: ${smallLink.length} characters`);
console.log(`30 people, 10 expenses split among all: ${largeLink.length} characters`);
if (failures) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
