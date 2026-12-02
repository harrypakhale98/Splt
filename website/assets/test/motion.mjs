// Writes the site's motion tokens from the app's own: Motion in Splt/DesignSystem/Motion.swift and
// the settle moment's timings in Splt/Features/Settle/SettleCeremony.swift.
//
//   node website/assets/test/motion.mjs          print the tokens
//   node website/assets/test/motion.mjs --write  put them in website/assets/ink.css
//
// SwiftUI's springs are given by a perceptual duration and a bounce. The spring under them has a mass
// of 1, a stiffness of (2π / duration)² and a damping ratio of 1 - bounce, so a bounce of 0 is
// critically damped. A spring has no end, so a token runs until the spring is within a thousandth of
// where it is going and stays there; that is a little longer than the duration, which is the pace,
// not the length. The curve is CSS linear(): the spring sampled finely, then thinned to the fewest
// stops that stay within a quarter of a percent of it. Browsers without linear() get the cubic Bézier
// closest to the spring over the same time. demos.mjs checks ink.css holds exactly what this writes.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const site = join(here, "..", "..");
const repo = join(site, "..");
export const paths = {
  motion: join(repo, "Splt", "DesignSystem", "Motion.swift"),
  ceremony: join(repo, "Splt", "Features", "Settle", "SettleCeremony.swift"),
  ink: join(site, "assets", "ink.css"),
};
export const BEGIN = "/* Written by assets/test/motion.mjs from the Swift; run it with --write after changing either file. */";
export const END = "/* End of motion */";

// SwiftUI's presets, before any arguments
const PRESETS = { smooth: { duration: 0.5, bounce: 0 }, snappy: { duration: 0.5, bounce: 0.15 }, bouncy: { duration: 0.5, bounce: 0.3 }, spring: { duration: 0.5, bounce: 0 } };
const SETTLED = 0.001;
const TOLERANCE = 0.0025;

/** Reads an Animation written as `.smooth`, `.snappy(duration: 0.2)` or `.spring(duration: 0.45, bounce: 0.1)`. */
export function parseSpring(text) {
  const match = text.match(/\.(smooth|snappy|bouncy|spring)\b(?:\(([^)]*)\))?/);
  if (!match) return null;
  const spring = { ...PRESETS[match[1]] };
  for (const [, name, value] of (match[2] ?? "").matchAll(/(\w+):\s*(-?[\d.]+)/g)) {
    if (name === "duration") spring.duration = Number(value);
    if (name === "bounce") spring.bounce = Number(value);
    if (name === "extraBounce") spring.bounce += Number(value);
  }
  return spring;
}

/** The five tokens of Motion.swift, by name. */
export function readMotion(swift = readFileSync(paths.motion, "utf8")) {
  const tokens = {};
  for (const [, name, value] of swift.matchAll(/static let (\w+) = Animation(\.[^\n]+)/g)) {
    const spring = parseSpring(value);
    if (spring) tokens[name] = spring;
  }
  return tokens;
}

/** The settle moment's steps: what animates, how, and when it starts. */
export function readCeremony(swift = readFileSync(paths.ceremony, "utf8"), motion = readMotion()) {
  const curve = (call) => {
    const ease = call.match(/^\.(easeIn|easeOut|easeInOut|linear)\(duration: ([\d.]+)\)/);
    if (ease) return { ease: ease[1], duration: Number(ease[2]) };
    const token = call.match(/^Motion\.(\w+)/);
    if (token) return { ...motion[token[1]], token: token[1] };
    return parseSpring(call);
  };
  const [reduced, full] = swift.split(/\n\s*return\n/);
  const fade = curve(reduced.match(/withAnimation\(([^{]+)\)\s*\{/)[1].trim());
  const steps = [];
  let at = 0;
  for (const [, sleep, call, change] of full.matchAll(/Task\.sleep\(for: \.milliseconds\((\d+)\)\)|withAnimation\(([^{]+)\)\s*\{([^}]*)\}/g)) {
    if (sleep) {
      at += Number(sleep);
    } else {
      steps.push({ at: at / 1000, change: change.trim().match(/\.(\w+) =/)[1], ...curve(call.trim()) });
    }
  }
  return { fade, steps };
}

/** Where a spring released from rest at 0 is at `t`, heading for 1. */
export function springAt({ duration, bounce }, t) {
  const omega = (2 * Math.PI) / duration;
  const zeta = bounce >= 0 ? 1 - bounce : 1 / (1 + bounce);
  if (Math.abs(zeta - 1) < 1e-9) return 1 - Math.exp(-omega * t) * (1 + omega * t);
  if (zeta < 1) {
    const damped = omega * Math.sqrt(1 - zeta * zeta);
    return 1 - Math.exp(-zeta * omega * t) * (Math.cos(damped * t) + ((zeta * omega) / damped) * Math.sin(damped * t));
  }
  const root = omega * Math.sqrt(zeta * zeta - 1);
  const [fast, slow] = [-zeta * omega - root, -zeta * omega + root];
  return 1 + (slow * Math.exp(fast * t) - fast * Math.exp(slow * t)) / (fast - slow);
}

/** How long the spring takes to come within a thousandth of 1 and stay, to the hundredth of a second. */
export function settlingTime(spring) {
  let last = 0;
  for (let t = 0; t < spring.duration * 6; t += 0.0005) {
    if (Math.abs(1 - springAt(spring, t)) > SETTLED) last = t;
  }
  return Math.ceil(last * 100) / 100;
}

const round = (value, places) => Number(value.toFixed(places));
// numbers as the site's CSS writes them, with no leading zero
const short = (value) => `${value}`.replace(/^(-?)0\./, "$1.");

/** The spring over `time` seconds as linear() stops, [progress, at], thinned within the tolerance. */
export function springStops(spring, time = settlingTime(spring)) {
  const samples = Array.from({ length: 2001 }, (_, index) => {
    const at = index / 2000;
    return [index === 2000 ? 1 : springAt(spring, at * time), at];
  });
  // keep a stop wherever dropping it would bend the line too far from the spring
  const keep = new Set([0, samples.length - 1]);
  const split = (from, to) => {
    let worst = -1;
    let far = TOLERANCE;
    for (let index = from + 1; index < to; index += 1) {
      const share = (samples[index][1] - samples[from][1]) / (samples[to][1] - samples[from][1]);
      const line = samples[from][0] + share * (samples[to][0] - samples[from][0]);
      const off = Math.abs(samples[index][0] - line);
      if (off > far) [far, worst] = [off, index];
    }
    if (worst < 0) return;
    keep.add(worst);
    split(from, worst);
    split(worst, to);
  };
  split(0, samples.length - 1);
  return [...keep].sort((a, b) => a - b).map((index) => [round(samples[index][0], 3), round(samples[index][1] * 100, 1)]);
}

export function linearEasing(stops) {
  return `linear(${stops.map(([value, at], index) => (index === 0 || index === stops.length - 1 ? short(value) : `${short(value)} ${at}%`)).join(", ")})`;
}

/** Progress of cubic-bezier(x1, y1, x2, y2) at time x. */
export function bezierAt([x1, y1, x2, y2], x) {
  const curve = (a, b, s) => 3 * a * s * (1 - s) ** 2 + 3 * b * s * s * (1 - s) + s ** 3;
  let low = 0;
  let high = 1;
  for (let step = 0; step < 40; step += 1) {
    const middle = (low + high) / 2;
    if (curve(x1, x2, middle) < x) low = middle;
    else high = middle;
  }
  return curve(y1, y2, (low + high) / 2);
}

/** The cubic Bézier closest to the spring, by least squares, with a plain downhill search. */
export function fitBezier(spring, time = settlingTime(spring)) {
  const xs = Array.from({ length: 81 }, (_, index) => index / 80);
  const target = xs.map((x) => springAt(spring, x * time));
  const cost = (p) => {
    if (p[0] < 0 || p[0] > 1 || p[2] < 0 || p[2] > 1) return Infinity;
    return xs.reduce((sum, x, index) => sum + (bezierAt(p, x) - target[index]) ** 2, 0);
  };
  let best = [0.3, 0.7, 0.2, 1];
  let score = cost(best);
  for (let size = 0.1; size > 0.001; size /= 2) {
    for (let improved = true; improved; ) {
      improved = false;
      for (let axis = 0; axis < 4; axis += 1) {
        for (const sign of [1, -1]) {
          const next = best.slice();
          next[axis] = round(next[axis] + sign * size, 4);
          const nextScore = cost(next);
          if (nextScore < score) [best, score, improved] = [next, nextScore, true];
        }
      }
    }
  }
  return best.map((value) => round(value, 2));
}

const seconds = (value) => `${short(round(value, 2))}s`;
const EASES = { easeIn: "ease-in", easeOut: "ease-out", easeInOut: "ease-in-out", linear: "linear" };

/** The tokens, as [name, comment, value with linear(), value without]. */
export function tokens(motion = readMotion(), ceremony = readCeremony(undefined, motion)) {
  const spring = (value) => {
    const time = settlingTime(value);
    return [`${seconds(time)} ${linearEasing(springStops(value, time))}`, `${seconds(time)} cubic-bezier(${fitBezier(value, time).map(short).join(", ")})`];
  };
  const describe = ({ duration, bounce }) => `spring, ${duration} seconds, bounce ${bounce}`;
  const list = [];
  for (const [name, value] of Object.entries(motion)) list.push([`--motion-${name}`, `Motion.${name}: ${describe(value)}`, ...spring(value)]);
  const named = { contraction: "contract", ring: "ring", rolled: "roll", finished: "finish" };
  for (const step of ceremony.steps) {
    const name = `--ceremony-${named[step.change] ?? step.change}`;
    if (step.token) {
      list.push([name, `the ${step.change} step: Motion.${step.token}`, `var(--motion-${step.token})`, `var(--motion-${step.token})`]);
    } else if (step.ease) {
      const value = `${seconds(step.duration)} ${EASES[step.ease]}`;
      list.push([name, `the ${step.change} step: ${step.ease}, ${step.duration} seconds`, value, value]);
    } else {
      list.push([name, `the ${step.change} step: ${describe(step)}`, ...spring(step)]);
    }
    list.push([`${name}-at`, null, seconds(step.at), seconds(step.at)]);
  }
  const fade = `${seconds(ceremony.fade.duration)} ${EASES[ceremony.fade.ease]}`;
  list.push(["--ceremony-fade", `with Reduce Motion: one ${ceremony.fade.ease}, ${ceremony.fade.duration} seconds`, fade, fade]);
  return list;
}

/** The block that goes in ink.css. */
export function block(list = tokens()) {
  const line = ([name, comment, value]) => `${comment ? `  /* ${comment} */\n` : ""}  ${name}: ${value};`;
  const fallback = list.filter(([, , modern, old]) => modern !== old);
  return [
    BEGIN,
    ":root {",
    ...list.map(([name, comment, , old]) => line([name, comment, old])),
    "}",
    "@supports (transition-timing-function: linear(0, 1)) {",
    "  :root {",
    ...fallback.map(([name, , modern]) => `    ${name}: ${modern};`),
    "  }",
    "}",
    END,
  ].join("\n");
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const text = block();
  if (process.argv.includes("--write")) {
    const css = readFileSync(paths.ink, "utf8");
    const start = css.indexOf(BEGIN);
    const end = css.indexOf(END);
    const next = start >= 0 && end > start ? css.slice(0, start) + text + css.slice(end + END.length) : `${css.trimEnd()}\n\n${text}\n`;
    writeFileSync(paths.ink, next);
    console.log(`wrote the motion tokens to ${paths.ink}`);
  } else {
    console.log(text);
  }
}
