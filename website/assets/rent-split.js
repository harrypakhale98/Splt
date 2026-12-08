// The rent split calculator: a month's rent shared equally, by room size, half equally and half by room
// size, or by income, to the cent.
//
// Money is a whole number of minor units, as in the app, never a fraction of a dollar. Room sizes (in
// hundredths of a square foot or meter) and incomes are weights, and the rent is shared the way the app's
// LargestRemainderAllocator shares it: each person gets the whole units of their exact share, and the
// units left over go one at a time to the largest remainders, ties to the earlier person. The sums are
// done with BigInt, so large weights stay exact. An extra, like a private bathroom, is added to that
// person and taken off the others in proportion to what they pay, so the total never changes.
// website/assets/test/rent-split.mjs checks the arithmetic. Nothing is stored and nothing is sent anywhere.

(function () {
  "use strict";

  // MARK: The arithmetic

  const MAX_DIGITS = 9;
  const MIN_PEOPLE = 2;
  const MAX_PEOPLE = 10;
  const METHODS = ["equal", "size", "half", "income"];

  // "1,234.56", "1.234,56", "12,5" or "$40" in minor units, or null. A separator with more digits after
  // it than the currency has is a thousands separator. The same as calculator.js.
  function parseMinor(text, digits) {
    const cleaned = String(text).replace(/[^\d.,]/g, "");
    if (!/\d/.test(cleaned)) return null;
    const last = Math.max(cleaned.lastIndexOf("."), cleaned.lastIndexOf(","));
    let whole = cleaned;
    let fraction = "";
    if (last >= 0) {
      const after = cleaned.slice(last + 1);
      if (digits > 0 && after.length <= digits && /^\d*$/.test(after)) {
        whole = cleaned.slice(0, last);
        fraction = after;
      }
    }
    whole = whole.replace(/[.,]/g, "").replace(/^0+(?=\d)/, "");
    if (!/^\d*$/.test(whole) || whole.length > MAX_DIGITS) return null;
    const minor = Number(whole || "0") * 10 ** digits + Number((fraction + "0".repeat(digits)).slice(0, digits) || "0");
    return Number.isSafeInteger(minor) ? minor : null;
  }

  // An amount that may be left empty: 0 when it is, otherwise as parseMinor
  function parseOptional(text, digits) {
    return String(text).trim() === "" ? 0 : parseMinor(text, digits);
  }

  // A room size in hundredths of a unit: "150", "12.5" or "1,200"
  function parseSize(text) {
    return parseMinor(text, 2);
  }

  // `total` shared by `weights`, adding up exactly, or null when the weights don't add up to anything
  function allocate(total, weights) {
    if (!Number.isSafeInteger(total) || total < 0) return null;
    if (!weights.every((weight) => Number.isSafeInteger(weight) && weight >= 0)) return null;
    const big = weights.map((weight) => BigInt(weight));
    const sum = big.reduce((a, b) => a + b, 0n);
    if (sum === 0n) return null;
    const amount = BigInt(total);
    const shares = big.map((weight) => (amount * weight) / sum);
    const remainders = big.map((weight) => (amount * weight) % sum);
    let left = amount - shares.reduce((a, b) => a + b, 0n);
    const order = weights.map((_, index) => index).sort((a, b) =>
      remainders[a] === remainders[b] ? a - b : (remainders[a] > remainders[b] ? -1 : 1));
    for (const index of order) {
      if (left === 0n) break;
      shares[index] += 1n;
      left -= 1n;
    }
    return shares.map(Number);
  }

  // Each person's weight for a method, or null when one is missing
  function weightsFor(method, people) {
    const count = people.length;
    if (method === "equal") return people.map(() => 1);
    if (method === "size" || method === "half") {
      if (!people.every((person) => Number.isSafeInteger(person.size) && person.size > 0)) return null;
      if (method === "size") return people.map((person) => person.size);
      // half equally and half by size: rent × (1/2n + size/2S), which is in proportion to S + n × size
      const total = people.reduce((sum, person) => sum + person.size, 0);
      return people.map((person) => total + count * person.size);
    }
    if (method === "income") {
      if (!people.every((person) => Number.isSafeInteger(person.income) && person.income >= 0)) return null;
      if (people.every((person) => person.income === 0)) return null;
      return people.map((person) => person.income);
    }
    return null;
  }

  // Each person's rent, or the reason there isn't one: "people", "rent", "size", "income" or "extra"
  function calculate(rent, method, people) {
    if (people.length < MIN_PEOPLE || people.length > MAX_PEOPLE) return { error: "people" };
    if (!Number.isSafeInteger(rent) || rent < 0) return { error: "rent" };
    const weights = weightsFor(method, people);
    if (!weights) return { error: method === "income" ? "income" : "size" };
    const base = allocate(rent, weights);
    if (!base) return { error: "rent" };
    const shares = base.slice();
    for (let payer = 0; payer < people.length; payer += 1) {
      const extra = people[payer].extra || 0;
      if (extra === 0) continue;
      if (!Number.isSafeInteger(extra) || extra < 0) return { error: "extra" };
      const off = allocate(extra, base.map((share, index) => (index === payer ? 0 : share)));
      if (!off) return { error: "extra" };
      shares[payer] += extra;
      off.forEach((amount, index) => { shares[index] -= amount; });
    }
    if (shares.some((share) => share < 0)) return { error: "extra" };
    return { shares, base };
  }

  // What a share comes to per square foot or meter, in minor units, rounded half up
  function rate(share, size) {
    return Math.floor((share * 200 + size) / (2 * size));
  }

  const math = { parseMinor, parseOptional, parseSize, allocate, weightsFor, calculate, rate, METHODS, MIN_PEOPLE, MAX_PEOPLE };
  if (typeof module === "object" && module && module.exports) {
    module.exports = math;
    return;
  }
  if (typeof document === "undefined") return;

  // MARK: The form on the page

  const form = document.querySelector("[data-rent]");
  if (!form) return;
  const field = (name) => form.querySelector(`[name="${name}"]`);
  const mates = form.querySelector("[data-mates]");
  const addButton = form.querySelector("[data-add]");
  const rows = form.querySelector('[data-out="rows"]');
  const detail = form.querySelector('[data-out="detail"]');
  const rateHead = form.querySelector("[data-rate]");
  const rentInput = field("rent");
  const currencyInput = field("currency");
  const unitInput = field("unit");
  const unitField = unitInput.closest("label");
  const locale = navigator.language || "en-US";
  const UNITS = { sqft: "sq ft", m2: "m²" };
  const MESSAGES = {
    people: `Add ${MIN_PEOPLE} to ${MAX_PEOPLE} roommates.`,
    rent: "Enter the rent.",
    size: "Enter a size for every room.",
    income: "Enter each person's income.",
    extraText: "Check the extras. Leave one empty if there isn't one.",
    extra: "The extras come to more than the others pay.",
  };

  const mateRows = () => Array.from(mates.querySelectorAll("[data-mate]"));
  const part = (row, name) => row.querySelector(`[name="mate-${name}"]`);
  const flag = (input, bad) => input.setAttribute("aria-invalid", String(bad));
  const filled = (input) => input.value.trim() !== "";

  function cell(text, numeric, hidden) {
    const td = document.createElement("td");
    td.textContent = text;
    if (numeric) td.className = "num";
    if (hidden) td.hidden = true;
    return td;
  }

  function update() {
    const checked = form.querySelector('[name="method"]:checked');
    const method = checked ? checked.value : "size";
    const bySize = method === "size" || method === "half";
    const unit = UNITS[unitInput.value] || UNITS.sqft;
    const currency = currencyInput.value;
    const format = new Intl.NumberFormat(locale, { style: "currency", currency });
    const whole = new Intl.NumberFormat(locale, { style: "currency", currency, minimumFractionDigits: 0, maximumFractionDigits: 0 });
    const percent = new Intl.NumberFormat(locale, { style: "percent", maximumFractionDigits: 1 });
    const digits = format.resolvedOptions().maximumFractionDigits;
    const scale = 10 ** digits;

    unitField.hidden = !bySize;
    rateHead.hidden = !bySize;
    rateHead.textContent = `Per ${unit}`;

    const rent = parseMinor(rentInput.value, digits);
    flag(rentInput, rent === null && filled(rentInput));
    const list = mateRows();
    const people = list.map((row, index) => {
      const nameInput = part(row, "name");
      const sizeInput = part(row, "size");
      const incomeInput = part(row, "income");
      const extraInput = part(row, "extra");
      const name = nameInput.value.trim() || `Roommate ${index + 1}`;
      nameInput.setAttribute("placeholder", `Roommate ${index + 1}`);
      sizeInput.closest("label").hidden = !bySize;
      incomeInput.closest("label").hidden = method !== "income";
      row.querySelector("[data-size-label]").textContent = `Room, ${unit}`;
      const size = parseSize(sizeInput.value);
      const income = parseMinor(incomeInput.value, digits);
      const extra = parseOptional(extraInput.value, digits);
      flag(sizeInput, bySize && filled(sizeInput) && !(size > 0));
      flag(incomeInput, method === "income" && filled(incomeInput) && income === null);
      flag(extraInput, extra === null);
      const remove = row.querySelector("[data-remove]");
      remove.setAttribute("aria-label", `Remove ${name}`);
      remove.disabled = list.length <= MIN_PEOPLE;
      return { name, size, income, extra };
    });
    addButton.disabled = list.length >= MAX_PEOPLE;

    let result;
    if (rent === null) result = { error: "rent" };
    else if (people.some((person) => person.extra === null)) result = { error: "extraText" };
    else result = calculate(rent, method, people);

    if (result.error) {
      rows.replaceChildren(...people.map((person) => {
        const tr = document.createElement("tr");
        tr.append(cell(person.name), cell("–", true), cell("–", true), cell("–", true, !bySize));
        return tr;
      }));
      detail.textContent = MESSAGES[result.error];
      return;
    }

    const { shares } = result;
    const money = shares.every((share) => share % scale === 0)
      ? (minor) => whole.format(minor / scale)
      : (minor) => format.format(minor / scale);
    rows.replaceChildren(...people.map((person, index) => {
      const share = shares[index];
      const tr = document.createElement("tr");
      tr.append(
        cell(person.name),
        cell(money(share), true),
        cell(percent.format(rent === 0 ? 0 : share / rent), true),
        cell(bySize ? format.format(rate(share, person.size) / scale) : "–", true, !bySize),
      );
      return tr;
    }));
    const total = shares.reduce((sum, share) => sum + share, 0);
    detail.textContent = shares.length <= 4
      ? `${shares.map(money).join(" + ")} = ${money(total)}, so it adds up exactly.`
      : `The ${shares.length} shares add up to ${money(total)}, exactly the rent.`;
  }

  addButton.addEventListener("click", () => {
    const list = mateRows();
    if (list.length >= MAX_PEOPLE) return;
    const row = list[list.length - 1].cloneNode(true);
    for (const input of row.querySelectorAll("input")) {
      input.removeAttribute("value");
      input.value = "";
      input.setAttribute("aria-invalid", "false");
    }
    mates.append(row);
    update();
    part(row, "name").focus();
  });

  mates.addEventListener("click", (event) => {
    const button = event.target.closest("[data-remove]");
    if (!button) return;
    const list = mateRows();
    if (list.length <= MIN_PEOPLE) return;
    const index = list.indexOf(button.closest("[data-mate]"));
    list[index].remove();
    update();
    const left = mateRows();
    part(left[Math.min(index, left.length - 1)], "name").focus();
  });

  form.addEventListener("submit", (event) => event.preventDefault());
  form.addEventListener("input", update);
  form.addEventListener("change", update);
  form.hidden = false;
  update();
})();
