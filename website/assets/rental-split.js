// The vacation rental split calculator: the cost of the nights shared by nights stayed, the fees shared
// evenly, and a guest of honor's share covered by the others in proportion to their nights.
//
// Money is a whole number of minor units, as in the app, never a fraction of a dollar. Every split goes
// through one largest-remainder allocator: each guest gets the floor of their exact share, and the
// units left over go one at a time to the largest remainders, ties to the earlier guest, so the shares
// always add up. website/assets/test/rental-split.mjs checks the arithmetic. Nothing is stored and
// nothing is sent anywhere.

(function () {
  "use strict";

  // MARK: The arithmetic

  const MIN_GUESTS = 2;
  const MAX_GUESTS = 20;
  const MAX_NIGHTS = 365;

  // money.js reads typed amounts the way the app does
  const parseMinor = (...args) => SpltMoney.parseMinor(...args);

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

  // a ÷ b for whole numbers, as a whole quotient and remainder, without trusting float division
  function divide(a, b) {
    let quotient = Math.floor(a / b);
    let remainder = a - quotient * b;
    while (remainder < 0) { quotient -= 1; remainder += b; }
    while (remainder >= b) { quotient += 1; remainder -= b; }
    return [quotient, remainder];
  }

  // Shares `total` in proportion to `weights`. Each gets the floor of its exact share; the units left over
  // go one at a time to the largest remainders. Ties go to the lower `rank`, which is the earlier guest
  // unless a rank is given. A weight of 0 gets nothing.
  function allocate(total, weights, rank) {
    const order = rank || weights.map((_, index) => index);
    const sum = weights.reduce((acc, weight) => acc + weight, 0);
    if (sum === 0) return weights.map(() => 0);
    const parts = weights.map((weight) => divide(total * weight, sum));
    const shares = parts.map(([quotient]) => quotient);
    let left = total - shares.reduce((acc, share) => acc + share, 0);
    const turns = weights.map((_, index) => index)
      .sort((a, b) => parts[b][1] - parts[a][1] || order[a] - order[b]);
    for (let turn = 0; left > 0; turn += 1) {
      shares[turns[turn]] += 1;
      left -= 1;
    }
    return shares;
  }

  // Ranks for an even split: a cent left over goes to the guest who stays longer, then the earlier one,
  // so staying more nights never costs less
  function longerFirst(nights) {
    const rank = new Array(nights.length);
    nights.map((count, index) => [count, index])
      .sort((a, b) => b[0] - a[0] || a[1] - b[1])
      .forEach(([, index], position) => { rank[index] = position; });
    return rank;
  }

  // stay and fees in minor units, each guest's nights, and whether each is a guest of honor.
  // Null when nobody pays.
  function calculate(stay, fees, nights, honored) {
    const flags = nights.map((_, index) => Boolean(honored && honored[index]));
    if (flags.every(Boolean)) return null;
    const personNights = nights.reduce((acc, count) => acc + count, 0);
    const stayShares = allocate(stay, nights);
    const feeShares = allocate(fees, nights.map(() => 1), longerFirst(nights));
    const covered = flags.reduce((acc, flag, index) => acc + (flag ? stayShares[index] + feeShares[index] : 0), 0);
    const coverShares = allocate(covered, nights.map((count, index) => (flags[index] ? 0 : count)));
    const guests = nights.map((count, index) => ({
      nights: count,
      stay: stayShares[index],
      fees: feeShares[index],
      cover: flags[index] ? 0 : coverShares[index],
      honored: flags[index],
      total: flags[index] ? 0 : stayShares[index] + feeShares[index] + coverShares[index],
    }));
    const [perNight] = divide(2 * stay + personNights, 2 * personNights);
    return {
      stay, fees, total: stay + fees, personNights, covered,
      // the cost of one person-night, rounded half up, and whether that is exact
      perNight, exact: stay % personNights === 0,
      guests,
    };
  }

  // MARK: The words, shared with the test so the page's own numbers can be checked

  const plural = (count, one, many) => `${count} ${count === 1 ? one : many}`;

  function perNightDetail(result, money) {
    return `${money(result.stay)} ÷ ${plural(result.personNights, "person-night", "person-nights")}${result.exact ? "" : ", rounded"}.`;
  }

  function guestDetail(guest, honorCount, money) {
    const nights = plural(guest.nights, "night", "nights");
    if (guest.honored) return `${nights}. Their ${money(guest.stay + guest.fees)} is covered by the others.`;
    const cover = guest.cover > 0 ? ` + ${money(guest.cover)} for the ${honorCount === 1 ? "guest" : "guests"} of honor` : "";
    return `${nights} ${money(guest.stay)} + fees ${money(guest.fees)}${cover}`;
  }

  function checkLine(result, money) {
    const sum = result.guests.reduce((acc, guest) => acc + guest.total, 0);
    return sum === result.total
      ? `The shares add up to ${money(sum)}, the stay plus the fees, to the cent.`
      : `The shares come to ${money(sum)}, not ${money(result.total)}.`;
  }

  const math = {
    parseMinor, readMoney, zero, allocate, longerFirst, calculate, perNightDetail, guestDetail, checkLine,
    MIN_GUESTS, MAX_GUESTS, MAX_NIGHTS,
  };
  if (typeof module === "object" && module && module.exports) {
    module.exports = math;
    return;
  }
  if (typeof document === "undefined") return;

  // MARK: The form on the page

  const form = document.querySelector("[data-rental]");
  if (!form) return;
  const field = (name) => form.querySelector(`[name="${name}"]`);
  const out = (name) => form.querySelector(`[data-out="${name}"]`);
  const list = form.querySelector("[data-guests]");
  const addButton = form.querySelector("[data-add]");
  const stayInput = field("stay");
  const cleaningInput = field("cleaning");
  const otherInput = field("other");
  const nightsInput = field("nights");
  const currencyInput = field("currency");
  const locale = navigator.language || "en-US";

  const rows = () => Array.from(list.querySelectorAll("[data-guest]"));
  const part = (row, name) => row.querySelector(`[name="guest-${name}"]`);

  // Labels follow the order and the names, and the buttons the limits
  function relabel() {
    const all = rows();
    all.forEach((row, index) => {
      const number = index + 1;
      const name = part(row, "name").value.trim();
      row.querySelector("legend").textContent = `Guest ${number}`;
      part(row, "name").setAttribute("placeholder", `Guest ${number}`);
      const remove = row.querySelector("[data-remove]");
      const hidden = remove.querySelector(".hidden");
      if (hidden.textContent !== ` ${name || `guest ${number}`}`) hidden.textContent = ` ${name || `guest ${number}`}`;
      remove.disabled = all.length <= MIN_GUESTS;
    });
    addButton.disabled = all.length >= MAX_GUESTS;
  }

  function element(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.setAttribute("class", className);
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function showNothing(message) {
    out("per").textContent = "–";
    out("detail").textContent = message;
    out("shares").replaceChildren();
    out("check").textContent = "";
  }

  function update() {
    relabel();
    const format = new Intl.NumberFormat(locale, { style: "currency", currency: currencyInput.value });
    const digits = format.resolvedOptions().maximumFractionDigits;
    const money = (minor) => format.format(minor / 10 ** digits);
    const currency = currencyInput.value;
    const stay = readMoney(stayInput.value, digits, currency, "the cost of the nights", true);
    const cleaning = readMoney(cleaningInput.value, digits, currency, "the cleaning fee", false);
    const other = readMoney(otherInput.value, digits, currency, "the other fees", false);
    for (const input of [stayInput, cleaningInput, otherInput]) input.setAttribute("placeholder", zero(digits));
    const nightsValue = Number(nightsInput.value);
    const nightsValid = Number.isInteger(nightsValue) && nightsValue >= 1 && nightsValue <= MAX_NIGHTS;
    stayInput.setAttribute("aria-invalid", String(stay.value === null));
    cleaningInput.setAttribute("aria-invalid", String(cleaning.value === null));
    otherInput.setAttribute("aria-invalid", String(other.value === null));
    nightsInput.setAttribute("aria-invalid", String(!nightsValid));

    const guests = rows().map((row, index) => {
      const input = part(row, "nights");
      const count = Number(input.value);
      if (nightsValid) input.setAttribute("max", String(nightsValue));
      const valid = Number.isInteger(count) && count >= 1 && count <= (nightsValid ? nightsValue : MAX_NIGHTS);
      input.setAttribute("aria-invalid", String(!valid));
      return { name: part(row, "name").value.trim() || `Guest ${index + 1}`, nights: count, valid, honored: part(row, "honor").checked };
    });

    const moneyProblem = stay.problem || cleaning.problem || other.problem;
    if (moneyProblem) return showNothing(moneyProblem);
    if (!nightsValid) return showNothing(`Enter 1 to ${MAX_NIGHTS} nights booked.`);
    if (!guests.every((guest) => guest.valid)) return showNothing(`Each guest stays 1 to ${plural(nightsValue, "night", "nights")}.`);
    const result = calculate(stay.value, cleaning.value + other.value, guests.map((guest) => guest.nights), guests.map((guest) => guest.honored));
    if (!result) return showNothing("At least one guest has to pay.");

    const honorCount = result.guests.filter((guest) => guest.honored).length;
    out("per").textContent = money(result.perNight);
    out("detail").textContent = perNightDetail(result, money);
    out("shares").replaceChildren(...result.guests.map((guest, index) => {
      const item = element("li");
      const line = element("p", "share");
      line.append(element("span", "", guests[index].name), element("span", "figure", money(guest.total)));
      item.append(line, element("p", "small", guestDetail(guest, honorCount, money)));
      return item;
    }));
    out("check").textContent = checkLine(result, money);
  }

  function addGuest() {
    const all = rows();
    if (all.length >= MAX_GUESTS) return;
    const row = all[all.length - 1].cloneNode(true);
    const name = part(row, "name");
    const nights = part(row, "nights");
    const honor = part(row, "honor");
    name.removeAttribute("value");
    name.value = "";
    const stayed = Number(nightsInput.value);
    nights.value = String(Number.isInteger(stayed) && stayed >= 1 && stayed <= MAX_NIGHTS ? stayed : 1);
    honor.removeAttribute("checked");
    honor.checked = false;
    all[all.length - 1].after(row);
    update();
    name.focus();
  }

  list.addEventListener("click", (event) => {
    const button = event.target.closest("[data-remove]");
    if (!button || button.disabled || rows().length <= MIN_GUESTS) return;
    const row = button.closest("[data-guest]");
    const index = rows().indexOf(row);
    row.remove();
    update();
    const left = rows();
    part(left[Math.min(index, left.length - 1)], "name").focus();
  });
  addButton.addEventListener("click", addGuest);
  form.addEventListener("submit", (event) => event.preventDefault());
  form.addEventListener("input", update);
  form.addEventListener("change", update);
  form.hidden = false;
  update();
})();
