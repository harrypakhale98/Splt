// The split by item calculator: each person pays for what they had, with tax and tip shared in proportion.
//
// Money is a whole number of minor units, as in the app, never a fraction of a dollar. The bill splits the
// way the app's itemized split does (SplitCalculator+Itemized.swift): each item is shared equally by the
// people who had it, with the odd cent going round from item to item, and then tax and tip are shared in
// proportion to each person's items, the odd cent going to the earlier person. Every share comes from the
// same largest remainder rule as the app's LargestRemainderAllocator, so everyone's totals always add up to
// the bill. website/assets/test/split-by-item.mjs checks the arithmetic. Nothing is stored and nothing is
// sent anywhere.

(function () {
  "use strict";

  // MARK: The arithmetic

  const MIN_PEOPLE = 2;
  const MAX_PEOPLE = 20;
  const MAX_ITEMS = 50;

  // money.js reads typed amounts the way the app does
  const parseMinor = (...args) => SpltMoney.parseMinor(...args);

  const parsePercent = (...args) => SpltMoney.parsePercent(...args);

  // READ MONEY: the same in every calculator, which demos.mjs checks.
  // Reads a typed amount with money.js. Gives { value } in minor units, or { value: null, problem } in the
  // calculators' words: what to enter when it's empty and needed, that it's too large past money.js's
  // billion, that the currency has no decimals, or else to check it. `what` names the field, as in "the
  // amount for Cabin". An empty amount that isn't needed is 0.
  const NO_DECIMALS = { JPY: "Yen" };
  function readMoney(text, digits, currency, what, required) {
    const typed = String(text).trim();
    if (typed === "") return required ? { value: null, problem: `Enter ${what}.` } : { value: 0 };
    const value = SpltMoney.parseMinor(typed, digits);
    if (value !== null) return { value };
    if (digits < 2 && SpltMoney.parseMinor(typed, 2) !== null) {
      return { value: null, problem: `${NO_DECIMALS[currency] || "This currency"} has no decimals.` };
    }
    const body = typed.replace(/[^\d.,]/g, "");
    const point = /[.,]\d{1,2}$/.test(body) ? Math.max(body.lastIndexOf("."), body.lastIndexOf(",")) : body.length;
    const whole = body.slice(0, point).replace(/\D/g, "");
    if (whole !== "" && Number(whole) * 10 ** digits >= SpltMoney.MAX_MINOR) return { value: null, problem: "That amount is too large." };
    return { value: null, problem: `Check ${what}.` };
  }

  // What an amount field shows when it's empty: no decimals for a currency without them
  const zero = (digits) => (digits > 0 ? `0.${"0".repeat(digits)}` : "0");
  // END READ MONEY

  // A percent in basis points of an amount, rounded half up to the minor unit
  function percentOf(minor, points) {
    return Number((BigInt(minor) * BigInt(points) + 5000n) / 10000n);
  }

  // Shares `total` in proportion to `weights` so the parts add up exactly. Each part is rounded down, then
  // the units left over go one at a time to the parts with the largest remainders. Ties go to the earliest
  // position, counted from `offset`. BigInt keeps the products exact.
  function allocate(total, weights, offset = 0) {
    const count = weights.length;
    if (count === 0) return [];
    const big = weights.map((weight) => BigInt(weight));
    const sum = big.reduce((a, b) => a + b, 0n);
    if (sum === 0n) return weights.map(() => 0);
    const amount = BigInt(total);
    const parts = big.map((weight) => (amount * weight) / sum);
    const remainders = big.map((weight) => (amount * weight) % sum);
    const left = Number(amount - parts.reduce((a, b) => a + b, 0n));
    const start = ((offset % count) + count) % count;
    const order = weights.map((_, index) => index).sort((a, b) => {
      if (remainders[a] !== remainders[b]) return remainders[a] > remainders[b] ? -1 : 1;
      return ((a - start + count) % count) - ((b - start + count) % count);
    });
    for (const index of order.slice(0, left)) parts[index] += 1n;
    return parts.map((part) => Number(part));
  }

  // people: how many. items: [{ price, who }], where who lists the indexes of the people who had it, at
  // least one. Tax is an amount, or with taxPoints a percent of the items. The tip is tipPoints percent of
  // the items, or of the items plus tax with tipOnTax.
  function calculate({ people, items, tax = 0, taxPoints = null, tipPoints = 0, tipOnTax = false }) {
    const itemShares = Array.from({ length: people }, () => 0);
    const had = Array.from({ length: people }, () => 0);
    let subtotal = 0;
    items.forEach((item, index) => {
      const who = [...new Set(item.who)].sort((a, b) => a - b);
      if (who.length === 0) throw new RangeError("Every item needs someone who had it.");
      const parts = allocate(item.price, who.map(() => 1), index);
      who.forEach((person, at) => {
        itemShares[person] += parts[at];
        had[person] = 1;
      });
      subtotal += item.price;
    });
    const taxTotal = taxPoints === null ? tax : percentOf(subtotal, taxPoints);
    const tipTotal = percentOf(tipOnTax ? subtotal + taxTotal : subtotal, tipPoints);
    // With nothing to go by, tax and tip are shared equally by the people who had something
    let weights = subtotal > 0 ? itemShares : had;
    if (!weights.some((weight) => weight > 0)) weights = weights.map(() => 1);
    const taxes = allocate(taxTotal, weights);
    const tips = allocate(tipTotal, weights);
    const totals = itemShares.map((share, index) => share + taxes[index] + tips[index]);
    return { subtotal, tax: taxTotal, tip: tipTotal, total: subtotal + taxTotal + tipTotal, items: itemShares, taxes, tips, totals };
  }

  const math = { parseMinor, parsePercent, readMoney, zero, percentOf, allocate, calculate, MIN_PEOPLE, MAX_PEOPLE, MAX_ITEMS };
  if (typeof module === "object" && module && module.exports) {
    module.exports = math;
    return;
  }
  if (typeof document === "undefined") return;

  // MARK: The form on the page

  const form = document.querySelector("[data-item-calculator]");
  if (!form) return;
  const field = (name) => form.querySelector(`[name="${name}"]`);
  const out = (name) => form.querySelector(`[data-out="${name}"]`);
  const peopleList = form.querySelector("[data-people]");
  const itemList = form.querySelector("[data-items]");
  const addPersonButton = form.querySelector('[data-action="add-person"]');
  const addItemButton = form.querySelector('[data-action="add-item"]');
  const taxInput = field("tax");
  const taxMode = field("tax-mode");
  const tipInput = field("tip");
  const tipOn = field("tip-on");
  const currencyInput = field("currency");
  const rowsOut = out("rows");
  const locale = navigator.language || "en-US";

  const highest = (selector, attribute) =>
    Math.max(0, ...[...form.querySelectorAll(selector)].map((node) => Number(node.getAttribute(attribute).slice(1)) || 0));
  let nextPerson = highest("[data-person]", "data-person") + 1;
  let nextItem = highest("[data-item]", "data-item") + 1;

  function el(tag, attributes = {}, text) {
    const node = document.createElement(tag);
    for (const [key, value] of Object.entries(attributes)) node.setAttribute(key, value);
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function setText(node, text) {
    if (node && node.textContent !== text) node.textContent = text;
  }

  const personRows = () => [...peopleList.querySelectorAll("[data-person]")];
  const itemRows = () => [...itemList.querySelectorAll("[data-item]")];
  const personName = (row, index) => row.querySelector('[name="person"]').value.trim() || `Person ${index + 1}`;
  const itemName = (row, index) => row.querySelector('[name="item"]').value.trim() || `item ${index + 1}`;

  function chip(personId, name, checked) {
    const label = el("label", { class: "calc-chip" });
    const box = el("input", { type: "checkbox", value: personId });
    box.checked = checked;
    label.append(box, el("span", { "data-name": personId }, name));
    return label;
  }

  function removeButton(action, name) {
    const button = el("button", { type: "button", class: "calc-remove", "data-action": action }, "Remove");
    button.append(el("span", { class: "hidden" }, ` ${name}`));
    return button;
  }

  function personRow(id, index) {
    const row = el("div", { class: "ic-row", "data-person": id });
    const label = el("label", { class: "ic-grow" });
    label.append(
      el("span", { class: "hidden" }, `Person ${index + 1}`),
      el("input", { name: "person", autocomplete: "off", spellcheck: "false", maxlength: "40", placeholder: `Person ${index + 1}` }),
    );
    row.append(label, removeButton("remove-person", `Person ${index + 1}`));
    return row;
  }

  function itemRow(id, index) {
    const row = el("div", { class: "ic-item", "data-item": id });
    const top = el("div", { class: "ic-item-top" });
    const name = el("label", { class: "ic-grow" });
    name.append(el("span", {}, "Item"), el("input", { name: "item", autocomplete: "off", maxlength: "60", placeholder: `Item ${index + 1}` }));
    const price = el("label");
    price.append(el("span", {}, "Price"), el("input", { name: "price", inputmode: "decimal", autocomplete: "off", placeholder: "0.00" }));
    top.append(name, price, removeButton("remove-item", `item ${index + 1}`));
    const who = el("fieldset", { class: "calc-who" });
    const legend = el("legend");
    legend.append(el("span", { "aria-hidden": "true" }, "Who had it"), el("span", { class: "hidden" }, `Who had item ${index + 1}`));
    const chips = el("div", { class: "calc-chips" });
    personRows().forEach((person, at) => chips.append(chip(person.getAttribute("data-person"), personName(person, at), false)));
    who.append(legend, chips);
    row.append(top, who);
    return row;
  }

  function resultRow(id) {
    const row = el("tr", { "data-person": id });
    row.append(
      el("th", { scope: "row" }),
      el("td", { class: "ic-part figure", "data-label": "Items", "data-part": "items" }),
      el("td", { class: "ic-part figure", "data-label": "Tax", "data-part": "tax" }),
      el("td", { class: "ic-part figure", "data-label": "Tip", "data-part": "tip" }),
      el("td", { class: "ic-total figure", "data-part": "total" }),
    );
    return row;
  }

  // Names, labels and limits that follow the people and items
  function refresh() {
    const people = personRows();
    const names = new Map();
    people.forEach((row, index) => {
      const name = personName(row, index);
      names.set(row.getAttribute("data-person"), name);
      const input = row.querySelector('[name="person"]');
      setText(row.querySelector("label .hidden"), `Person ${index + 1}`);
      if (input.getAttribute("placeholder") !== `Person ${index + 1}`) input.setAttribute("placeholder", `Person ${index + 1}`);
      const remove = row.querySelector('[data-action="remove-person"]');
      setText(remove.querySelector(".hidden"), ` ${name}`);
      remove.disabled = people.length <= MIN_PEOPLE;
    });
    addPersonButton.disabled = people.length >= MAX_PEOPLE;

    const items = itemRows();
    items.forEach((row, index) => {
      const name = itemName(row, index);
      const input = row.querySelector('[name="item"]');
      if (input.getAttribute("placeholder") !== `Item ${index + 1}`) input.setAttribute("placeholder", `Item ${index + 1}`);
      const remove = row.querySelector('[data-action="remove-item"]');
      setText(remove.querySelector(".hidden"), ` ${name}`);
      remove.disabled = items.length <= 1;
      setText(row.querySelector("legend .hidden"), `Who had ${name}`);
      for (const span of row.querySelectorAll("[data-name]")) setText(span, names.get(span.getAttribute("data-name")) || "");
    });
    addItemButton.disabled = items.length >= MAX_ITEMS;
    return names;
  }

  function showRows(people, result, money) {
    people.forEach(([id, name], index) => {
      let row = rowsOut.querySelector(`tr[data-person="${id}"]`);
      if (!row) row = resultRow(id);
      if (rowsOut.children[index] !== row) rowsOut.insertBefore(row, rowsOut.children[index] || null);
      setText(row.querySelector("th"), name);
      setText(row.querySelector('[data-part="items"]'), result ? money(result.items[index]) : "–");
      setText(row.querySelector('[data-part="tax"]'), result ? money(result.taxes[index]) : "–");
      setText(row.querySelector('[data-part="tip"]'), result ? money(result.tips[index]) : "–");
      setText(row.querySelector('[data-part="total"]'), result ? money(result.totals[index]) : "–");
    });
    while (rowsOut.children.length > people.length) rowsOut.lastElementChild.remove();
  }

  function update() {
    const people = [...refresh()];
    const position = new Map(people.map(([id], index) => [id, index]));
    const format = new Intl.NumberFormat(locale, { style: "currency", currency: currencyInput.value });
    const digits = format.resolvedOptions().maximumFractionDigits;
    const money = (minor) => format.format(minor / 10 ** digits);
    let problem = null;

    const currency = currencyInput.value;
    const items = [];
    let skipped = 0;
    itemRows().forEach((row, index) => {
      const priceInput = row.querySelector('[name="price"]');
      priceInput.setAttribute("placeholder", zero(digits));
      const name = itemName(row, index);
      // a new row left empty doesn't count yet
      if (priceInput.value.trim() === "" && row.querySelector('[name="item"]').value.trim() === "") {
        priceInput.setAttribute("aria-invalid", "false");
        skipped += 1;
        return;
      }
      const price = readMoney(priceInput.value, digits, currency, `the price for ${name}`, true);
      priceInput.setAttribute("aria-invalid", String(price.value === null));
      const who = [...row.querySelectorAll('input[type="checkbox"]:checked')]
        .map((box) => position.get(box.value))
        .filter((at) => at !== undefined);
      if (price.value === null) {
        problem = problem || price.problem;
      } else if (who.length === 0) {
        if (price.value > 0) problem = problem || `Tick who had ${name}.`;
      } else {
        items.push({ price: price.value, who });
      }
    });

    const percentTax = taxMode.value === "percent";
    const taxRead = percentTax
      ? { value: parsePercent(taxInput.value), problem: "Enter a tax from 0 to 100%." }
      : readMoney(taxInput.value, digits, currency, "the tax", false);
    const tax = taxRead.value;
    taxInput.setAttribute("aria-invalid", String(tax === null));
    taxInput.setAttribute("placeholder", percentTax ? "0" : zero(digits));
    const tipPoints = parsePercent(tipInput.value);
    tipInput.setAttribute("aria-invalid", String(tipPoints === null));
    if (tax === null) problem = problem || taxRead.problem;
    if (tipPoints === null) problem = problem || "Enter a tip from 0 to 100%.";
    if (!problem && !items.some((item) => item.price > 0)) problem = "Enter what each item cost, and tick who had it.";

    if (problem) {
      showRows(people, null, money);
      setText(out("detail"), problem);
      for (const name of ["subtotal", "tax", "tip", "total"]) setText(out(name), "–");
      return;
    }
    const result = calculate({
      people: people.length,
      items,
      tax: percentTax ? 0 : tax,
      taxPoints: percentTax ? tax : null,
      tipPoints,
      tipOnTax: tipOn.value === "total",
    });
    showRows(people, result, money);
    const sum = result.totals.reduce((a, b) => a + b, 0);
    const left = skipped === 0 ? "" : ` ${skipped === 1 ? "1 empty item is" : `${skipped} empty items are`} left out.`;
    setText(out("detail"), (sum === result.total
      ? `Everyone's totals add up to ${money(sum)}, exactly the bill with tax and tip.`
      : `The totals come to ${money(sum)}, but the bill is ${money(result.total)}.`) + left);
    setText(out("subtotal"), money(result.subtotal));
    setText(out("tax"), money(result.tax));
    setText(out("tip"), money(result.tip));
    setText(out("total"), money(result.total));
  }

  function focusIn(row, name, fallback) {
    const target = row ? row.querySelector(`[name="${name}"]`) : null;
    (target || fallback).focus();
  }

  function addPerson() {
    if (personRows().length >= MAX_PEOPLE) return;
    const id = `p${nextPerson++}`;
    const row = personRow(id, personRows().length);
    peopleList.append(row);
    for (const item of itemRows()) item.querySelector(".calc-chips").append(chip(id, "", false));
    row.querySelector("input").focus();
  }

  function removePerson(row) {
    if (personRows().length <= MIN_PEOPLE) return;
    const id = row.getAttribute("data-person");
    const next = row.nextElementSibling || row.previousElementSibling;
    row.remove();
    for (const box of itemList.querySelectorAll(`input[value="${id}"]`)) box.closest(".calc-chip").remove();
    focusIn(next, "person", addPersonButton);
  }

  function addItem() {
    if (itemRows().length >= MAX_ITEMS) return;
    const row = itemRow(`i${nextItem++}`, itemRows().length);
    itemList.append(row);
    row.querySelector('[name="item"]').focus();
  }

  function removeItem(row) {
    if (itemRows().length <= 1) return;
    const next = row.nextElementSibling || row.previousElementSibling;
    row.remove();
    focusIn(next, "item", addItemButton);
  }

  form.addEventListener("click", (event) => {
    const button = event.target.closest("button[data-action]");
    if (!button || !form.contains(button) || button.disabled) return;
    const action = button.getAttribute("data-action");
    if (action === "add-person") addPerson();
    else if (action === "remove-person") removePerson(button.closest("[data-person]"));
    else if (action === "add-item") addItem();
    else if (action === "remove-item") removeItem(button.closest("[data-item]"));
    update();
  });
  form.addEventListener("submit", (event) => event.preventDefault());
  form.addEventListener("input", update);
  form.addEventListener("change", update);
  form.hidden = false;
  update();
})();
