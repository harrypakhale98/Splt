// The welcome tour's sample dinner on the home page: the app's Split Bar, to drag in a browser.
//
// The arithmetic is a copy of the app's: SplitBarMath (detents, minimum, 1 percent steps), SplitBarLayout
// (no segment drawn narrower than 28 points) and LargestRemainderAllocator (cents that add up). The page
// works without this script, as a choice of three splits. website/assets/test/demos.mjs checks every
// drag position and every reachable split against fixtures written by OnboardingDemoModelTests, so the
// numbers here are the app's to the cent. Nothing is stored and nothing is sent anywhere.

(function () {
  "use strict";

  // MARK: The app's arithmetic

  const SCALE = 10000;

  // SplitBarMath.minimumSegment
  function minimumSegment(count, scale) {
    if (count <= 0 || scale <= 0) return 0;
    const wanted = Math.max(Math.trunc((scale * 3) / 100), 1);
    const room = Math.trunc(scale / (count * 2));
    return Math.max(Math.min(wanted, room), Math.min(1, Math.trunc(scale / count)));
  }

  // SplitBarMath.equalWeights: the odd units go to the first segments
  function equalWeights(count, scale) {
    const base = Math.trunc(scale / count);
    const extra = scale - base * count;
    return Array.from({ length: count }, (_, index) => base + (index < extra ? 1 : 0));
  }

  function equalBoundaries(count, scale) {
    let running = 0;
    return equalWeights(count, scale).slice(0, -1).map((weight) => (running += weight));
  }

  // SplitBarMath.detents, without whole amount detents: the sample's bar is in basis points
  const EQUAL = 0;
  const PERCENT = 2;
  function detents(divider, count, scale) {
    const found = [];
    const equal = equalBoundaries(count, scale);
    if (divider < equal.length) found.push({ position: equal[divider], kind: EQUAL });
    const step = Math.trunc((scale * 5) / 100);
    if (step >= 1) for (let position = step; position < scale; position += step) found.push({ position, kind: PERCENT });
    return found;
  }

  // SplitBarMath.drag
  function drag(divider, raw, weights, found, freeStep, minimum, threshold) {
    if (divider < 0 || divider + 1 >= weights.length) return { weights, snapped: null, changed: false };
    const prefix = weights.slice(0, divider).reduce((a, b) => a + b, 0);
    const pair = weights[divider] + weights[divider + 1];
    const low = prefix + minimum;
    const high = prefix + pair - minimum;
    if (low > high) return { weights, snapped: null, changed: false };

    const clamped = Math.min(Math.max(raw, low), high);
    let near = null;
    for (const detent of found) {
      if (detent.position < low || detent.position > high || Math.abs(detent.position - clamped) > threshold) continue;
      if (
        near === null ||
        detent.kind < near.kind ||
        (detent.kind === near.kind && Math.abs(detent.position - clamped) < Math.abs(near.position - clamped))
      ) {
        near = detent;
      }
    }

    let position;
    if (near) {
      position = near.position;
    } else {
      const step = Math.max(freeStep, 1);
      position = Math.min(Math.max(Math.trunc((clamped + Math.trunc(step / 2)) / step) * step, low), high);
    }
    const next = weights.slice();
    next[divider] = position - prefix;
    next[divider + 1] = pair - next[divider];
    return {
      weights: next,
      snapped: near ? (near.kind === EQUAL ? "equal" : "percent") : null,
      changed: next.some((weight, index) => weight !== weights[index]),
    };
  }

  // SplitBarMath.dragDivider, with the sample's settings: free steps of 1 percent, snapping within 1.5 percent
  function dragDivider(divider, fraction, weights) {
    const threshold = Math.max(Math.trunc((SCALE * 150) / SCALE), 1);
    // Swift's rounded() rounds halves away from zero, as Math.round does for positive numbers
    const raw = Math.round(Math.min(Math.max(fraction, 0), 1) * SCALE);
    return drag(divider, raw, weights, detents(divider, weights.length, SCALE), 100, minimumSegment(weights.length, SCALE), threshold);
  }

  // SplitBarMath.nudge, for the keyboard: one percent at a time
  function nudge(index, step, weights) {
    const minimum = minimumSegment(weights.length, SCALE);
    if (index < 0 || index >= weights.length || weights.length < 2) return weights;
    const last = index === weights.length - 1;
    const divider = last ? index - 1 : index;
    const direction = last ? -1 : 1;
    const pair = weights[divider] + weights[divider + 1];
    const left = Math.min(Math.max(weights[divider] + direction * step, minimum), pair - minimum);
    if (left < minimum || pair - left < minimum) return weights;
    const next = weights.slice();
    next[divider] = left;
    next[divider + 1] = pair - left;
    return next;
  }

  // LargestRemainderAllocator.allocate, in BigInt as Swift works in Int128
  function allocate(total, weights) {
    const sum = weights.reduce((a, b) => a + BigInt(b), 0n);
    if (sum === 0n) return weights.map(() => 0);
    const sign = total < 0 ? -1n : 1n;
    const magnitude = BigInt(total) * sign;
    const parts = [];
    const remainders = [];
    let allocated = 0n;
    for (const weight of weights) {
      const product = magnitude * BigInt(weight);
      parts.push(product / sum);
      remainders.push(product % sum);
      allocated += product / sum;
    }
    const order = parts.map((_, index) => index).sort((a, b) => {
      if (remainders[a] !== remainders[b]) return remainders[a] > remainders[b] ? -1 : 1;
      return a - b;
    });
    for (const index of order.slice(0, Number(magnitude - allocated))) parts[index] += 1n;
    return parts.map((part) => Number(part * sign));
  }

  // SplitBarLayout.make, for two or more segments: nobody is drawn narrower than 28 points
  function layout(weights, width, minimum = 28) {
    const count = weights.length;
    const usable = Math.max(width, 0);
    const natural = weights.map((weight) => (usable * Math.max(weight, 0)) / SCALE);
    let widths = natural.slice();
    const floor = Math.min(minimum, usable / count / 2);
    if (count * floor >= usable) {
      widths = weights.map(() => usable / count);
    } else {
      const pinned = new Set();
      for (;;) {
        const free = widths.map((_, index) => index).filter((index) => !pinned.has(index));
        const remaining = usable - pinned.size * floor;
        const freeNatural = free.reduce((a, index) => a + natural[index], 0);
        if (freeNatural <= 0) break;
        let changed = false;
        for (const index of free) {
          if ((natural[index] / freeNatural) * remaining < floor) {
            pinned.add(index);
            changed = true;
          }
        }
        if (!changed) {
          for (const index of free) widths[index] = (natural[index] / freeNatural) * remaining;
          break;
        }
      }
      for (const index of pinned) widths[index] = floor;
    }
    const visual = [0];
    const truth = [0];
    let running = 0;
    widths.forEach((segment, index) => {
      visual.push(visual[index] + segment);
      running += weights[index];
      truth.push(Math.min(running / SCALE, 1));
    });
    return { widths, visual, truth };
  }

  // SplitBarLayout.fraction(forX:): where a pointer on the drawn bar stands in the real split
  function fractionForX(shape, x) {
    const { visual, truth } = shape;
    const last = visual[visual.length - 1];
    if (visual.length < 2 || last <= 0) return 0;
    const clamped = Math.min(Math.max(x, 0), last);
    for (let index = 1; index < visual.length; index += 1) {
      if (clamped <= visual[index]) {
        const span = visual[index] - visual[index - 1];
        if (span <= 0) return truth[index];
        return truth[index - 1] + ((clamped - visual[index - 1]) / span) * (truth[index] - truth[index - 1]);
      }
    }
    return truth[truth.length - 1];
  }

  // What each person pays: equal parts, or the percentages, with cents that add up
  function shares(method, weights, total) {
    return allocate(total, method === "equal" ? weights.map(() => 1) : weights);
  }

  const moneyFormat = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" });
  const percentFormat = new Intl.NumberFormat("en-US", { style: "percent", maximumFractionDigits: 1 });
  const money = (minor) => moneyFormat.format(Math.abs(minor) / 100);
  const percent = (weight) => percentFormat.format(weight / SCALE);

  const math = { SCALE, minimumSegment, equalWeights, dragDivider, nudge, allocate, layout, fractionForX, shares, money, percent };
  if (typeof module === "object" && module && module.exports) {
    module.exports = math;
    return;
  }
  if (typeof document === "undefined") return;

  // MARK: The bar on the page

  const root = document.querySelector("[data-split-demo]");
  if (!root) return;
  const TOTAL = Number(root.dataset.total);
  const FRIEND = root.dataset.friend;

  let method = "equal";
  let weights = equalWeights(2, SCALE);
  let dragging = false;

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  // Segments say what the app's do: money while it's equal, percentages after the first change
  const bar = el("div", "splitbar live");
  const segments = [0, 1].map((index) => {
    const segment = el("div", `seg ${index === 0 ? "you" : "friend"}`);
    const name = el("span", "name", index === 0 ? "You" : FRIEND);
    const value = el("span", "value");
    segment.append(name, value);
    bar.append(segment);
    return { segment, name, value };
  });
  const handle = el("div", "handle");
  const grip = el("div", "grip");
  grip.setAttribute("aria-hidden", "true");
  const callout = el("div", "callout");
  callout.setAttribute("aria-hidden", "true");
  const calloutParts = [0, 1].map((index) => {
    const part = el("span", `part ${index === 0 ? "you" : "friend"}`);
    const name = el("span", "who", index === 0 ? "You" : FRIEND);
    const value = el("b");
    part.append(el("i"), name, value);
    callout.append(part);
    return value;
  });

  // The keyboard and screen readers move it one percent at a time, as VoiceOver does in the app
  const range = el("input", "range");
  range.type = "range";
  range.min = String(minimumSegment(2, SCALE));
  range.max = String(SCALE - minimumSegment(2, SCALE));
  range.step = "100";
  range.setAttribute("aria-label", "Your part of the dinner");
  bar.append(handle, grip, callout, range);

  const shareLine = el("p", "share");
  const shareValue = el("output", "figure");
  shareValue.setAttribute("aria-live", "off");
  shareLine.append(el("span", null, `${FRIEND}'s share`), shareValue);

  function render() {
    const parts = shares(method, weights, TOTAL);
    const width = bar.clientWidth;
    const shape = layout(weights, width);
    segments.forEach(({ segment, name, value }, index) => {
      segment.style.setProperty("--w", `${shape.widths[index]}px`);
      const label = method === "equal" ? money(parts[index]) : percent(weights[index]);
      value.textContent = label;
      segment.classList.toggle("narrow", shape.widths[index] < 58);
      segment.classList.toggle("tiny", shape.widths[index] < 26);
      name.textContent = shape.widths[index] < 58 ? (index === 0 ? "Y" : FRIEND.slice(0, 1)) : index === 0 ? "You" : FRIEND;
    });
    const x = shape.visual[1];
    bar.style.setProperty("--x", `${x}px`);
    calloutParts[0].textContent = percent(weights[0]);
    calloutParts[1].textContent = percent(weights[1]);
    const half = callout.offsetWidth / 2;
    bar.style.setProperty("--cx", `${width > half * 2 ? Math.min(Math.max(x, half), width - half) : width / 2}px`);
    shareValue.textContent = money(parts[1]);
    range.value = String(weights[0]);
    range.setAttribute("aria-valuetext", `You ${money(parts[0])}, ${percent(weights[0])}. ${FRIEND} ${money(parts[1])}, ${percent(weights[1])}.`);
    return shape;
  }

  function leaveEqualSplit() {
    if (method !== "equal") return;
    method = "percentage";
    weights = equalWeights(2, SCALE);
  }

  let shape = null;
  grip.addEventListener("pointerdown", (event) => {
    if (event.button !== 0) return;
    event.preventDefault();
    // keeps the drag when the pointer leaves the grip; a pointer the browser can't capture still drags
    try {
      grip.setPointerCapture(event.pointerId);
    } catch {}
    dragging = true;
    bar.classList.add("dragging");
    shape = layout(weights, bar.clientWidth);
    move(event);
  });
  function move(event) {
    if (!dragging) return;
    const box = bar.getBoundingClientRect();
    leaveEqualSplit();
    const result = dragDivider(0, fractionForX(shape, event.clientX - box.left), weights);
    if (result.changed) weights = result.weights;
    shape = render();
  }
  grip.addEventListener("pointermove", move);
  function end() {
    if (!dragging) return;
    dragging = false;
    bar.classList.remove("dragging");
    render();
  }
  grip.addEventListener("pointerup", end);
  grip.addEventListener("pointercancel", end);
  grip.addEventListener("lostpointercapture", end);

  range.addEventListener("input", () => {
    leaveEqualSplit();
    const wanted = Number(range.value);
    // one step of the keyboard is one nudge; Page Up and Down, Home and End go further
    let next = weights;
    while (next[0] !== wanted) {
      const moved = nudge(0, wanted > next[0] ? 100 : -100, next);
      if (moved === next) break;
      next = moved;
    }
    weights = next;
    render();
  });

  // Swap the three set splits for the live bar
  const fallback = root.querySelector(".fallback");
  if (fallback) fallback.remove();
  const lead = root.querySelector("[data-js-lead]");
  if (lead) lead.textContent = lead.dataset.jsLead;
  root.querySelector(".stage").append(bar, shareLine);
  root.classList.add("is-live");

  // Puts the bar in place at once, with nothing sliding in: when it first appears and when the page
  // changes width. Only a step from the keyboard or letting go of a drag animates, as in the app.
  function place() {
    bar.classList.add("still");
    render();
    // reading the layout applies the new places before the transitions come back
    void bar.offsetWidth;
    bar.classList.remove("still");
  }
  place();
  new ResizeObserver(() => { if (!dragging) place(); }).observe(bar);
})();
