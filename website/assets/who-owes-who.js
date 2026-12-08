// The who owes who calculator: a group, what each person paid and who shared it, settled in the fewest payments.
//
// Money is a whole number of minor units, as in the app, never a fraction of a dollar. Each expense is
// shared the way the app's LargestRemainderAllocator shares equal parts: everyone pays the same, and the
// odd cents go to the first people in the list, so the shares add up to the amount and the balances add
// up to zero. The payments come from the app's own method, DebtSimplifier, GreedySettlement and
// ExactSettlement in Packages/SpltKit/Sources/SpltCore/Ledger: pay the largest debt to the largest credit,
// and for up to 12 people with open balances also split the group into as many zero-sum circles as
// possible, keeping whichever needs fewer payments. A person's place in the list stands in for the app's
// person id, so ties go to whoever comes first. website/assets/test/who-owes-who.mjs checks the arithmetic.
// Nothing is stored and nothing is sent anywhere.

(function () {
  "use strict";

  // MARK: The arithmetic

  const MIN_PEOPLE = 2;
  const MAX_PEOPLE = 20;
  const MAX_EXPENSES = 50;
  // Most people with open balances the exact search handles. The work grows as 2 to the power of the head count.
  const EXACT_LIMIT = 12;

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

  // Equal shares that add up: the first `extra` people pay one minor unit more
  function split(total, people) {
    const base = Math.floor(total / people);
    const extra = total - base * people;
    return Array.from({ length: people }, (_, index) => base + (index < extra ? 1 : 0));
  }

  // What each of `count` people paid, their share and their balance, paid minus share. Each expense is
  // { amount, payer, sharers }, with people as their place in the list.
  function balancesFor(count, expenses) {
    const paid = Array.from({ length: count }, () => 0);
    const share = Array.from({ length: count }, () => 0);
    for (const expense of expenses) {
      const sharers = Array.from(new Set(expense.sharers)).sort((a, b) => a - b);
      if (!(expense.amount > 0) || sharers.length === 0) continue;
      paid[expense.payer] += expense.amount;
      split(expense.amount, sharers.length).forEach((part, index) => { share[sharers[index]] += part; });
    }
    return { paid, share, balance: paid.map((amount, person) => amount - share[person]) };
  }

  // GreedySettlement: the largest, ties to the lower person
  function largest(entries) {
    let best = 0;
    for (let index = 1; index < entries.length; index += 1) {
      const candidate = entries[index];
      const current = entries[best];
      if (candidate.amount > current.amount || (candidate.amount === current.amount && candidate.person < current.person)) {
        best = index;
      }
    }
    return best;
  }

  // GreedySettlement: repeatedly pays the largest outstanding debt to the largest outstanding credit.
  // Takes [{ person, amount }] and returns [{ from, to, amount }].
  function greedyTransfers(entries) {
    const creditors = entries.filter((entry) => entry.amount > 0).map((entry) => ({ person: entry.person, amount: entry.amount }));
    const debtors = entries.filter((entry) => entry.amount < 0).map((entry) => ({ person: entry.person, amount: -entry.amount }));
    const result = [];
    while (creditors.length > 0 && debtors.length > 0) {
      const creditorIndex = largest(creditors);
      const debtorIndex = largest(debtors);
      const amount = Math.min(creditors[creditorIndex].amount, debtors[debtorIndex].amount);
      result.push({ from: debtors[debtorIndex].person, to: creditors[creditorIndex].person, amount });
      creditors[creditorIndex].amount -= amount;
      debtors[debtorIndex].amount -= amount;
      if (creditors[creditorIndex].amount === 0) creditors.splice(creditorIndex, 1);
      if (debtors[debtorIndex].amount === 0) debtors.splice(debtorIndex, 1);
    }
    return result;
  }

  // ExactSettlement: the fewest transfers, or null if too many people have open balances to search.
  //
  // A group of k people whose balances add up to zero can always settle among themselves with k - 1
  // transfers, and no fewer unless it contains a smaller zero-sum group. So the fewest transfers come
  // from cutting everyone into as many zero-sum groups as possible. A dynamic program over subsets finds
  // the largest number of groups, and each group settles with the greedy pass.
  function exactTransfers(balances) {
    const people = balances.map((amount, person) => ({ person, amount })).filter((entry) => entry.amount !== 0);
    if (people.length === 0) return [];
    if (people.length > EXACT_LIMIT) return null;
    const count = people.length;
    const full = (1 << count) - 1;
    const sums = new Array(full + 1).fill(0);
    const groups = new Array(full + 1).fill(0);
    const lastAdded = new Array(full + 1).fill(0);
    for (let mask = 1; mask <= full; mask += 1) {
      const lowest = 31 - Math.clz32(mask & -mask);
      sums[mask] = sums[mask & (mask - 1)] + people[lowest].amount;
      let best = -1;
      let bestIndex = 0;
      for (let index = 0; index < count; index += 1) {
        if ((mask & (1 << index)) === 0) continue;
        const previous = groups[mask ^ (1 << index)];
        if (previous > best) {
          best = previous;
          bestIndex = index;
        }
      }
      groups[mask] = best + (sums[mask] === 0 ? 1 : 0);
      lastAdded[mask] = bestIndex;
    }

    const order = [];
    for (let mask = full; mask !== 0; mask ^= 1 << lastAdded[mask]) order.push(lastAdded[mask]);
    order.reverse();

    const result = [];
    let block = [];
    let running = 0;
    for (const index of order) {
      block.push(people[index]);
      running += people[index].amount;
      if (running === 0) {
        result.push(...greedyTransfers(block));
        block = [];
      }
    }
    return result;
  }

  // DebtSimplifier: largest amount first, then by who pays, then by who's paid
  function sorted(payments) {
    return payments.slice().sort((a, b) => b.amount - a.amount || a.from - b.from || a.to - b.to);
  }

  // The plain greedy answer, without the exact search. Mostly useful for comparison.
  function greedy(balances) {
    return sorted(greedyTransfers(balances.map((amount, person) => ({ person, amount }))));
  }

  // DebtSimplifier.settle: balances that add up to zero, indexed by person, in the fewest payments
  function settle(balances) {
    const plain = greedyTransfers(balances.map((amount, person) => ({ person, amount })));
    const exact = exactTransfers(balances);
    return sorted(exact !== null && exact.length < plain.length ? exact : plain);
  }

  function compute(count, expenses) {
    const result = balancesFor(count, expenses);
    const total = result.paid.reduce((sum, amount) => sum + amount, 0);
    return { ...result, total, payments: settle(result.balance) };
  }

  const math = { parseMinor, readMoney, zero, split, balancesFor, greedy, settle, compute, MIN_PEOPLE, MAX_PEOPLE, MAX_EXPENSES, EXACT_LIMIT };
  if (typeof module === "object" && module && module.exports) {
    module.exports = math;
    return;
  }
  if (typeof document === "undefined") return;

  // MARK: The form on the page

  const form = document.querySelector("[data-who-owes-who]");
  if (!form) return;
  const peopleList = form.querySelector("[data-people]");
  const expenseList = form.querySelector("[data-expenses]");
  const addPersonButton = form.querySelector("[data-add-person]");
  const addExpenseButton = form.querySelector("[data-add-expense]");
  const currencyInput = form.querySelector('[name="currency"]');
  const out = (name) => form.querySelector(`[data-out="${name}"]`);
  const locale = navigator.language || "en-US";

  // New rows get keys after the highest one the page starts with
  let nextKey = 1;
  for (const row of form.querySelectorAll("[data-person], [data-expense]")) {
    const key = row.getAttribute("data-person") || row.getAttribute("data-expense");
    nextKey = Math.max(nextKey, Number(key.slice(1)) + 1 || 1);
  }

  function make(tag, className, text) {
    const element = document.createElement(tag);
    if (className) element.setAttribute("class", className);
    if (text !== undefined) element.textContent = text;
    return element;
  }

  function input(field, attributes) {
    const element = make("input");
    element.setAttribute("data-field", field);
    element.setAttribute("autocomplete", "off");
    for (const [name, value] of Object.entries(attributes)) element.setAttribute(name, value);
    return element;
  }

  function button(className, data, text) {
    const element = make("button", className, text);
    element.setAttribute("type", "button");
    element.setAttribute(data, "");
    return element;
  }

  // Remove, with whose row it is in words only a screen reader says
  function removeButton(data) {
    const element = button("calc-remove", data, "Remove");
    element.append(make("span", "hidden"));
    return element;
  }

  function setText(node, text) {
    if (node.textContent !== text) node.textContent = text;
  }

  const personRows = () => Array.from(peopleList.children);
  const expenseRows = () => Array.from(expenseList.children);

  function people() {
    return personRows().map((row, index) => ({
      key: row.getAttribute("data-person"),
      name: row.querySelector('[data-field="name"]').value.trim() || `Person ${index + 1}`,
      row,
    }));
  }

  function personRow(key) {
    const row = make("li", "who-person");
    row.setAttribute("data-person", key);
    const label = make("label");
    label.append(make("span", "hidden"), input("name", { maxlength: "40" }));
    row.append(label, removeButton("data-remove-person"));
    return row;
  }

  function sharerCheck(key, checked) {
    const label = make("label", "calc-chip");
    const box = input("sharer", { type: "checkbox", value: key });
    box.checked = checked;
    label.append(box, make("span"));
    return label;
  }

  function expenseRow(key, list) {
    const row = make("li", "who-expense");
    row.setAttribute("data-expense", key);
    const fields = make("div", "calc-fields");
    const what = make("label");
    what.append(make("span", null, "What for"), input("description", { maxlength: "60" }));
    const amount = make("label");
    amount.append(make("span", null, "Amount"), input("amount", { inputmode: "decimal" }));
    const payer = make("label");
    const select = make("select");
    select.setAttribute("data-field", "payer");
    payer.append(make("span", null, "Paid by"), select);
    fields.append(what, amount, payer);
    const shared = make("fieldset", "calc-who");
    const checks = make("div", "calc-chips");
    checks.setAttribute("data-sharers", "");
    shared.append(make("legend", null, "Split equally between"), checks);
    for (const person of list) checks.append(sharerCheck(person.key, true));
    const foot = make("div", "who-expense-foot");
    foot.append(removeButton("data-remove-expense"));
    row.append(fields, shared, foot);
    return row;
  }

  // The payer menu lists everyone in order. If the payer was removed, it asks again rather than guess.
  function syncPayer(select, list) {
    const current = select.value;
    const known = list.some((person) => person.key === current);
    while (select.firstChild) select.removeChild(select.firstChild);
    if (!known) {
      const choose = make("option", null, "Choose");
      choose.setAttribute("value", "");
      select.append(choose);
    }
    for (const person of list) {
      const option = make("option", null, person.name);
      option.setAttribute("value", person.key);
      select.append(option);
    }
    select.value = known ? current : "";
  }

  // One box per person, in list order. Someone new shares every expense until they're unticked.
  function syncSharers(container, list) {
    const existing = new Map(Array.from(container.querySelectorAll('[data-field="sharer"]')).map((box) => [box.value, box.closest("label")]));
    for (const person of list) {
      const label = existing.get(person.key) || sharerCheck(person.key, true);
      existing.delete(person.key);
      setText(label.querySelector("span"), person.name);
      container.append(label);
    }
    for (const label of existing.values()) label.remove();
  }

  const expenseName = (row, index) => row.querySelector('[data-field="description"]').value.trim() || `expense ${index + 1}`;

  // Labels, placeholders and Remove buttons follow the order and the names, and the buttons the limits
  function sync() {
    const list = people();
    list.forEach((person, index) => {
      setText(person.row.querySelector("label .hidden"), `Person ${index + 1}`);
      person.row.querySelector('[data-field="name"]').setAttribute("placeholder", `Person ${index + 1}`);
      const remove = person.row.querySelector("[data-remove-person]");
      setText(remove.querySelector(".hidden"), ` ${person.name}`);
      remove.disabled = list.length <= MIN_PEOPLE;
    });
    addPersonButton.disabled = list.length >= MAX_PEOPLE;
    const rows = expenseRows();
    rows.forEach((row, index) => {
      syncPayer(row.querySelector('[data-field="payer"]'), list);
      syncSharers(row.querySelector("[data-sharers]"), list);
      row.querySelector('[data-field="description"]').setAttribute("placeholder", `Expense ${index + 1}`);
      const remove = row.querySelector("[data-remove-expense]");
      setText(remove.querySelector(".hidden"), ` ${expenseName(row, index)}`);
      remove.disabled = rows.length <= 1;
    });
    addExpenseButton.disabled = rows.length >= MAX_EXPENSES;
  }

  function formatter(currency) {
    return new Intl.NumberFormat(locale, { style: "currency", currency });
  }

  function clear(element) {
    while (element.firstChild) element.removeChild(element.firstChild);
  }

  function update() {
    const currency = currencyInput.value;
    const format = formatter(currency);
    const digits = format.resolvedOptions().maximumFractionDigits;
    const money = (minor) => format.format(minor / 10 ** digits);
    const list = people();
    const place = new Map(list.map((person, index) => [person.key, index]));
    const expenses = [];
    let problem = null;
    let skipped = 0;

    expenseRows().forEach((row, index) => {
      const amountInput = row.querySelector('[data-field="amount"]');
      const select = row.querySelector('[data-field="payer"]');
      const description = row.querySelector('[data-field="description"]');
      const name = expenseName(row, index);
      amountInput.setAttribute("placeholder", zero(digits));
      // a new row left empty doesn't count yet
      if (amountInput.value.trim() === "" && description.value.trim() === "") {
        amountInput.setAttribute("aria-invalid", "false");
        select.setAttribute("aria-invalid", "false");
        skipped += 1;
        return;
      }
      const amount = readMoney(amountInput.value, digits, currency, `the amount for ${name}`, true);
      amountInput.setAttribute("aria-invalid", String(amount.value === null));
      const payer = place.get(select.value);
      select.setAttribute("aria-invalid", String(amount.value !== 0 && payer === undefined));
      const sharers = Array.from(row.querySelectorAll('[data-field="sharer"]'))
        .filter((box) => box.checked && place.has(box.value))
        .map((box) => place.get(box.value));
      if (amount.value === null) {
        if (!problem) problem = amount.problem;
      } else if (amount.value === 0) {
        // nothing spent, nothing to share
      } else if (payer === undefined) {
        if (!problem) problem = `Choose who paid for ${name}.`;
      } else if (sharers.length === 0) {
        if (!problem) problem = `Tick who shared ${name}.`;
      } else {
        expenses.push({ amount: amount.value, payer, sharers });
      }
    });

    const payments = out("payments");
    const balances = out("balances");
    clear(payments);
    clear(balances);
    if (problem || expenses.length === 0) {
      out("total").textContent = "–";
      out("detail").textContent = problem || "Add an amount to an expense.";
      return;
    }

    const result = compute(list.length, expenses);
    const count = result.payments.length;
    const left = skipped === 0 ? "" : ` ${skipped === 1 ? "1 empty expense is" : `${skipped} empty expenses are`} left out.`;
    out("total").textContent = money(result.total);
    out("detail").textContent = (count === 0
      ? "Everyone is even. Nothing to settle."
      : `${count} ${count === 1 ? "payment settles" : "payments settle"} everyone.`) + left;
    for (const payment of result.payments) {
      const item = make("li");
      const line = make("p", "share");
      line.append(make("span", null, `${list[payment.from].name} pays ${list[payment.to].name}`), make("span", "figure", money(payment.amount)));
      item.append(line);
      payments.append(item);
    }
    list.forEach((person, index) => {
      const row = make("tr");
      const name = make("th", null, person.name);
      name.setAttribute("scope", "row");
      const balance = result.balance[index];
      const status = balance > 0 ? make("td", "who-owed", "Owed ")
        : balance < 0 ? make("td", "who-owes", "Owes ") : make("td", "who-even", "Even");
      if (balance !== 0) status.append(make("span", "figure", money(Math.abs(balance))));
      row.append(name, make("td", "figure", money(result.paid[index])), make("td", "figure", money(result.share[index])), status);
      balances.append(row);
    });
  }

  function addPerson() {
    if (personRows().length >= MAX_PEOPLE) return;
    const row = personRow(`p${nextKey}`);
    nextKey += 1;
    peopleList.append(row);
    sync();
    update();
    row.querySelector("input").focus();
  }

  function addExpense() {
    if (expenseRows().length >= MAX_EXPENSES) return;
    const list = people();
    const row = expenseRow(`e${nextKey}`, list);
    nextKey += 1;
    expenseList.append(row);
    sync();
    const select = row.querySelector("select");
    if (list.length > 0) select.value = list[0].key;
    update();
    row.querySelector("input").focus();
  }

  // Takes a row away and moves focus to the next row's first field, or the previous row's if it was last
  function removeRow(row, field) {
    const next = row.nextElementSibling || row.previousElementSibling;
    row.remove();
    sync();
    update();
    next.querySelector(`[data-field="${field}"]`).focus();
  }

  form.addEventListener("submit", (event) => event.preventDefault());
  form.addEventListener("input", (event) => {
    const field = event.target.getAttribute("data-field");
    if (field === "name" || field === "description") sync();
    update();
  });
  form.addEventListener("change", (event) => {
    const target = event.target;
    // once the payer is chosen, the menu no longer needs its "Choose" line
    if (target.getAttribute("data-field") === "payer" && target.value !== "" && target.options[0] && target.options[0].value === "") {
      target.remove(0);
    }
    update();
  });
  form.addEventListener("click", (event) => {
    const control = event.target.closest("button");
    if (!control || !form.contains(control) || control.disabled) return;
    if (control.hasAttribute("data-add-person")) addPerson();
    if (control.hasAttribute("data-add-expense")) addExpense();
    if (control.hasAttribute("data-remove-person") && personRows().length > MIN_PEOPLE) removeRow(control.closest("li"), "name");
    if (control.hasAttribute("data-remove-expense") && expenseRows().length > 1) removeRow(control.closest("li"), "description");
  });
  form.hidden = false;
  sync();
  update();
})();
