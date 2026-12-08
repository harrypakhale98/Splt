// The bill split calculator: a bill, a tip and a number of people, split to the cent.
//
// Money is a whole number of minor units, as in the app, never a fraction of a dollar. The tip is rounded
// half up to the minor unit, and the total is shared the way the app's LargestRemainderAllocator shares
// equal parts: everyone pays the same, and the odd cents go to the first people so the shares add up.
// website/assets/test/demos.mjs checks the arithmetic. Nothing is stored and nothing is sent anywhere.

(function () {
  "use strict";

  // MARK: The arithmetic

  const MAX_DIGITS = 9;
  const MAX_PEOPLE = 50;

  // "1,234.56", "1.234,56", "12,5" or "$40" in minor units, or null. A separator with more digits after
  // it than the currency has is a thousands separator.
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

  // "15" or "12.5" percent in basis points, or null
  function parsePercent(text) {
    const cleaned = String(text).trim().replace(",", ".").replace(/%$/, "").trim();
    if (cleaned === "") return 0;
    if (!/^\d{1,3}(\.\d{0,2})?$/.test(cleaned)) return null;
    const [whole, fraction = ""] = cleaned.split(".");
    const points = Number(whole) * 100 + Number((fraction + "00").slice(0, 2));
    return points <= 10000 ? points : null;
  }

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

  const math = { parseMinor, parsePercent, tipFor, split, calculate, MAX_PEOPLE };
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
    const bill = parseMinor(billInput.value, digits);
    const points = parsePercent(tipInput.value);
    const people = Math.trunc(Number(peopleInput.value));
    billInput.setAttribute("aria-invalid", String(bill === null && billInput.value.trim() !== ""));
    tipInput.setAttribute("aria-invalid", String(points === null));
    const peopleValid = Number.isInteger(people) && people >= 1 && people <= MAX_PEOPLE;
    peopleInput.setAttribute("aria-invalid", String(!peopleValid));

    if (bill === null || points === null || !peopleValid) {
      out("each").textContent = "–";
      out("detail").textContent = !peopleValid ? `Enter 1 to ${MAX_PEOPLE} people.` : "Enter the bill and the tip.";
      out("tip").textContent = "–";
      out("total").textContent = "–";
      return;
    }
    const result = calculate(bill, points, people);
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
