// Checks join-site/, the small site that new invite links open on.
//
//   node website/assets/test/join-site.mjs            run the checks
//   node website/assets/test/join-site.mjs --pin-csp  rewrite the page's script hash after editing it

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");
const site = join(root, "join-site");
const read = (...path) => readFileSync(join(...path), "utf8");
const page = read(site, "index.html");
const script = page.match(/<script>([\s\S]*?)<\/script>/)[1];
const hash = createHash("sha256").update(script, "utf8").digest("base64");

if (process.argv.includes("--pin-csp")) {
  writeFileSync(join(site, "index.html"), page.replace(/script-src 'sha256-[^']*'/, `script-src 'sha256-${hash}'`));
  console.log(`pinned script hash sha256-${hash}`);
  process.exit(0);
}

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

// Runs the page's script at `address` and returns where it went and what it says.
function open(address) {
  const nodes = {};
  const node = (id) => (nodes[id] ||= { textContent: "", href: "" });
  const went = [];
  const listeners = {};
  const location = { hash: new URL(address).hash, replace: (target) => went.push(target) };
  const window = { location, addEventListener: (type, listener) => { listeners[type] = listener; } };
  vm.runInNewContext(script, { window, document: { getElementById: node } });
  return { nodes, went, location, listeners };
}

check("the CSP pins the inline script and allows nothing from other hosts", () => {
  const csp = page.match(/http-equiv="Content-Security-Policy" content="([^"]+)"/)[1];
  assert.ok(csp.includes(`script-src 'sha256-${hash}'`), "script hash is stale: run with --pin-csp");
  assert.ok(csp.startsWith("default-src 'none'"));
  assert.ok(!/https?:|\*|unsafe/.test(csp), "no hosts, wildcards or unsafe sources");
  assert.ok(page.includes('<meta name="referrer" content="no-referrer">'));
  assert.ok(!/<script[^>]+src=|<link[^>]+href="https?:/.test(page), "no external scripts or styles");
  assert.ok(!/url\(|@import/.test(read(site, "join.css")));
  assert.ok(!/innerHTML|fetch\(|localStorage|sendBeacon|XMLHttpRequest/.test(script));
});

check("an invite forwards to the invite page with the same fragment, the way the app writes it", () => {
  const swift = read(root, "Splt", "Features", "Groups", "BalanceLink", "BalanceLink.swift");
  assert.ok(swift.includes('"https://splt-app.com/b/"'), "the app's page address moved");
  const fragment = read(root, "website", "b", "test", "fixture.txt").trim().split("#")[1];
  const { went, nodes } = open("https://join.splt-app.com/#" + fragment);
  assert.deepEqual(went, ["https://splt-app.com/b/#" + fragment]);
  assert.equal(nodes.link.href, went[0], "a link to tap if the browser doesn't forward");
});

check("nothing in a link can send anyone to another site, or put the invite where a server sees it", () => {
  for (const fragment of ["//evil.example", "https://evil.example/", "@evil.example", "#x", "?a=b", "javascript:alert(1)"]) {
    const [target] = open("https://join.splt-app.com/#" + fragment).went;
    const url = new URL(target);
    assert.equal(url.origin + url.pathname + url.search, "https://splt-app.com/b/", fragment);
  }
});

check("without an invite it stays, and says what the address is for", () => {
  for (const address of ["https://join.splt-app.com/", "https://join.splt-app.com/#"]) assert.deepEqual(open(address).went, []);
  assert.ok(page.includes("Splt invites open here") && page.includes("<noscript>"));
  // a link pasted into the same tab still goes on
  const opened = open("https://join.splt-app.com/");
  opened.location.hash = "#abc";
  opened.listeners.hashchange();
  assert.deepEqual(opened.went, ["https://splt-app.com/b/#abc"]);
});

check("the association file claims every path for Splt", () => {
  const { details } = JSON.parse(read(site, ".well-known", "apple-app-site-association")).applinks;
  const main = JSON.parse(read(root, "website", ".well-known", "apple-app-site-association")).applinks.details;
  assert.deepEqual(details.map((entry) => entry.appIDs), main.map((entry) => entry.appIDs), "the same app as splt-app.com");
  assert.deepEqual(details[0].components.map(({ comment, ...rest }) => rest), [{ "/": "*" }]);
  assert.equal(read(site, "CNAME").trim(), "join.splt-app.com");
  read(site, ".nojekyll");
});

check("its colors are ink.css's", () => {
  const ink = read(root, "website", "assets", "ink.css");
  for (const [token] of read(site, "join.css").matchAll(/--\w+: #[0-9A-F]{6}/g)) assert.ok(ink.includes(token), token);
});

if (failures) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nall passed");
