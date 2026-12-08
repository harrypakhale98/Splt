// The bill split calculator: a bill, a tip and a number of people, split to the cent.
//
// Money is a whole number of minor units, as in the app, never a fraction of a dollar. The tip is rounded
// half up to the minor unit, and the total is shared the way the app's LargestRemainderAllocator shares
// equal parts: everyone pays the same, and the odd cents go to the first people so the shares add up.
// website/assets/test/demos.mjs checks the arithmetic. Nothing is stored and nothing is sent anywhere.

(function () {
  "use strict";

  // MARK: The arithmetic

  const MAX_PEOPLE = 50;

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

  // The tip on an amount, rounded half up to the minor unit
  function tipFor(minor, points) {
    return Math.floor((minor * points + 5000) / 10000);
  }

  // Equal shares that add up: the first `extra` people pay one minor unit more
  function split(total, people) {
    const base = Math.floor(total / people);
    const extra = total - base * people;
    return Array.from({ length: people }, (_, index) => base + (index < extra ? 1 : 0));
  }

  function calculate(bill, points, people) {
    const tip = tipFor(bill, points);
    const total = bill + tip;
    return { bill, tip, total, shares: split(total, people) };
  }

  const math = { parseMinor, parsePercent, readMoney, zero, tipFor, split, calculate, MAX_PEOPLE };
  if (typeof module === "object" && module && module.exports) {
    module.exports = math;
    return;
  }
  if (typeof document === "undefined") return;

  // MARK: The form on the page

  const form = document.querySelector("[data-calculator]");
  if (!form) return;
  const field = (name) => form.querySelector(`[name="${name}"]`);
  const out = (name) => form.querySelector(`[data-out="${name}"]`);
  const billInput = field("bill");
  const tipInput = field("tip");
  const peopleInput = field("people");
  const currencyInput = field("currency");
  const locale = navigator.language || "en-US";

  function formatter(currency) {
    return new Intl.NumberFormat(locale, { style: "currency", currency });
  }

  function update() {
    const format = formatter(currencyInput.value);
    const digits = format.resolvedOptions().maximumFractionDigits;
    const money = (minor) => format.format(minor / 10 ** digits);
    const bill = readMoney(billInput.value, digits, currencyInput.value, "the bill", true);
    const points = parsePercent(tipInput.value);
    const people = Number(peopleInput.value);
    billInput.setAttribute("placeholder", zero(digits));
    billInput.setAttribute("aria-invalid", String(bill.value === null));
    tipInput.setAttribute("aria-invalid", String(points === null));
    const peopleValid = Number.isInteger(people) && people >= 1 && people <= MAX_PEOPLE;
    peopleInput.setAttribute("aria-invalid", String(!peopleValid));

    const problem = bill.problem || (points === null ? "Enter a tip from 0 to 100%." : null)
      || (!peopleValid ? `Enter 1 to ${MAX_PEOPLE} people.` : null);
    if (problem) {
      out("each").textContent = "–";
      out("detail").textContent = problem;
      out("tip").textContent = "–";
      out("total").textContent = "–";
      return;
    }
    const result = calculate(bill.value, points, people);
    const high = result.shares[0];
    const low = result.shares[result.shares.length - 1];
    const more = result.shares.filter((share) => share === high).length;
    out("each").textContent = money(high);
    out("detail").textContent = high === low
      ? (people === 1 ? "You pay it all." : `Each of ${people} people pays the same.`)
      : `${more} ${more === 1 ? "person pays" : "people pay"} ${money(high)} and ${people - more} ${people - more === 1 ? "pays" : "pay"} ${money(low)}, so it adds up exactly.`;
    out("tip").textContent = money(result.tip);
    out("total").textContent = money(result.total);
  }

  form.addEventListener("submit", (event) => event.preventDefault());
  form.addEventListener("input", update);
  form.addEventListener("change", update);
  form.hidden = false;
  update();
})();
