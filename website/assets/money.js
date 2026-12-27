// Reading typed amounts for the calculators, the way the app does.
//
// A copy of SpltCore's MoneyParser: "12.5", "12,50", "$1,234.50", "1 234,56" and "1'234.50" all read as
// people mean them. A lone separator is a thousands separator only when it follows one to three digits,
// is followed by exactly three, and the currency has no minor units or the reader's locale groups with
// that character; otherwise it is the decimal point. A lone Arabic decimal mark (U+066B) is the decimal
// point whatever the locale groups with. Extra decimals must be zeros. A minus sign or
// parentheses make an amount negative, which the calculators refuse, rather than dropping the sign.
// Money is a whole number of minor units. website/assets/test/money.mjs checks it against the app's
// own cases. Nothing is stored and nothing is sent anywhere.

(function (root) {
  "use strict";

  // Kept far below 2^53, so a tip in basis points times an amount stays exact: a billion dollars.
  const MAX_MINOR = 100000000000;

  const ENGLISH = { decimal: ".", grouping: "," };

  // What the reader's locale writes between digits
  function separatorsFor(locale) {
    try {
      const parts = new Intl.NumberFormat(locale).formatToParts(1234567.5);
      const decimal = (parts.find((part) => part.type === "decimal") || {}).value;
      const grouping = (parts.find((part) => part.type === "group") || {}).value;
      return { decimal: decimal || ".", grouping: grouping || null };
    } catch (error) {
      return ENGLISH;
    }
  }

  const readerSeparators = typeof navigator === "object" && navigator && navigator.language
    ? separatorsFor(navigator.language)
    : ENGLISH;

  const isDigit = (ch) => ch >= "0" && ch <= "9";
  const isSeparator = (ch) => ch === "." || ch === ",";
  const isLetter = (ch) => /\p{L}/u.test(ch);
  const isCurrencySymbol = (ch) => /\p{Sc}/u.test(ch);
  const isSpace = (ch) => /\s/u.test(ch);

  function normalize(text, separators) {
    const own = separators.grouping && separators.grouping.length === 1 && separators.grouping > "\u007f" && !isSpace(separators.grouping)
      ? separators.grouping
      : null;
    return Array.from(String(text).replace(/[؜‎‏‪-‮⁦-⁩]/g, "")).map((ch) => {
      switch (ch) {
        case "−": case "–": case "—": return "-";
        case "٫": return ".";
        case "٬": case "،": case "⹁": case "߸": return ",";
        case " ": case " ": case " ": case "　": return " ";
        case "‘": case "’": return "'";
        default: {
          if (ch === own) return ",";
          // digits from any other script, such as Arabic-Indic or Myanmar, read as ASCII
          if (ch > "\u007f" && /\p{Nd}/u.test(ch)) {
            const value = Number.parseInt(ch.normalize("NFKD"), 10);
            if (Number.isInteger(value)) return String(value);
            // every script's digits run 0 to 9 in order, so a digit's value is how far it is from its run's start
            const code = ch.codePointAt(0);
            let back = 0;
            while (back < 64 && /\p{Nd}/u.test(String.fromCodePoint(code - back - 1))) back += 1;
            return String(back % 10);
          }
          return ch;
        }
      }
    });
  }

  // Whether the text around the number is only symbols and signs, and whether it says negative
  function readSign(prefix, suffix) {
    const around = prefix.concat(suffix);
    let minus = 0;
    let letterRun = 0;
    let lastLetter = " ";
    const all = around.concat([" "]);
    for (let index = 0; index < all.length; index += 1) {
      const ch = all[index];
      if (isLetter(ch)) {
        letterRun += 1;
        lastLetter = ch;
        continue;
      }
      // a lone letter is part of a symbol such as A$ or R$, or the rand (R) or quetzal (Q) before a space
      const isSymbol = isCurrencySymbol(ch) || (ch === " " && index < around.length && "RQ".includes(lastLetter));
      if (letterRun === 1 && !isSymbol) return null;
      letterRun = 0;
      if (ch === "-") minus += 1;
      else if (!["+", "(", ")", ".", " "].includes(ch) && !isSpace(ch) && !isCurrencySymbol(ch)) return null;
    }
    if (minus > 1) return null;
    return minus === 1 || (prefix.includes("(") && suffix.includes(")"));
  }

  function looksLikeGrouping(body, index, digits, separators) {
    const after = body.length - index - 1;
    if (index < 1 || index > 3 || body[0] === "0" || after !== 3) return false;
    if (digits === 0) return true;
    if (normalize(separators.decimal || "", separators)[0] === body[index]) return false;
    return normalize(separators.grouping || "", separators)[0] === body[index];
  }

  // "1 234,56" or "1'234.50": chunks after the first must be three digits
  function joinSpaceGroups(core) {
    const chunks = core.join("").split(/[ ']/);
    if (chunks.length < 2 || chunks.some((chunk) => chunk === "")) return null;
    let joined = "";
    for (let position = 0; position < chunks.length; position += 1) {
      const chunk = chunks[position];
      const isLast = position === chunks.length - 1;
      const digits = isLast ? chunk.match(/^\d*/)[0] : chunk;
      if (!/^\d*$/.test(digits)) return null;
      if (position === 0) {
        if (digits.length < 1 || digits.length > 3 || digits[0] === "0") return null;
      } else if (digits.length !== 3) {
        return null;
      }
      joined += chunk;
    }
    return Array.from(joined);
  }

  // Thousands groups: one to three digits, then groups of two or three, ending in three
  function joinGroups(region, separator) {
    const groups = region.join("").split(separator);
    if (groups.length < 2 || groups.some((group) => !/^\d+$/.test(group))) return null;
    if (groups[0].length > 3 || groups[0][0] === "0") return null;
    if (!groups.slice(1).every((group) => group.length === 2 || group.length === 3)) return null;
    if (groups[groups.length - 1].length !== 3) return null;
    return Array.from(groups.join(""));
  }

  // `arabicDecimal` says the typed text held an Arabic decimal mark: a lone separator is then the decimal point
  function readMagnitude(core, digits, separators, arabicDecimal) {
    const spaceGrouped = core.some((ch) => ch === " " || ch === "'");
    const body = spaceGrouped ? joinSpaceGroups(core) : core;
    if (!body || !body.every((ch) => isDigit(ch) || isSeparator(ch))) return null;

    const dots = [];
    const commas = [];
    body.forEach((ch, index) => {
      if (ch === ".") dots.push(index);
      if (ch === ",") commas.push(index);
    });
    let decimalIndex = null;
    let groupCharacter = null;
    if (spaceGrouped) {
      if (dots.length + commas.length > 1) return null;
      if (dots.length + commas.length === 1) decimalIndex = dots.concat(commas)[0];
    } else if (dots.length && commas.length) {
      const decimalIsDot = dots[dots.length - 1] > commas[commas.length - 1];
      const decimals = decimalIsDot ? dots : commas;
      if (decimals.length !== 1) return null;
      decimalIndex = decimals[0];
      groupCharacter = decimalIsDot ? "," : ".";
    } else {
      const marks = dots.length ? dots : commas;
      if (marks.length > 1) groupCharacter = body[marks[0]];
      else if (marks.length === 1) {
        if (!arabicDecimal && looksLikeGrouping(body, marks[0], digits, separators)) groupCharacter = body[marks[0]];
        else decimalIndex = marks[0];
      }
    }

    const integerRegion = body.slice(0, decimalIndex === null ? body.length : decimalIndex);
    let fraction = decimalIndex === null ? [] : body.slice(decimalIndex + 1);
    if (!fraction.every(isDigit)) return null;
    let integerDigits;
    if (groupCharacter) {
      integerDigits = joinGroups(integerRegion, groupCharacter);
      if (!integerDigits) return null;
    } else {
      if (!integerRegion.every(isDigit)) return null;
      integerDigits = integerRegion;
    }
    if (fraction.length > digits) {
      if (!fraction.slice(digits).every((ch) => ch === "0")) return null;
      fraction = fraction.slice(0, digits);
    }
    while (fraction.length < digits) fraction.push("0");
    const text = integerDigits.concat(fraction).join("").replace(/^0+(?=\d)/, "") || "0";
    if (text.length > 15) return null;
    const value = Number(text);
    return value <= MAX_MINOR ? value : null;
  }

  // A typed amount in minor units, or null when it can't be read, is too large, or is negative
  function parseMinor(text, digits, separators = readerSeparators) {
    const chars = normalize(text, separators);
    if (!chars.some((ch) => !isSpace(ch))) return null;
    let first = chars.findIndex(isDigit);
    if (first < 0) return null;
    let last = chars.length - 1;
    while (!isDigit(chars[last])) last -= 1;

    let start = first;
    if (start > 0 && isSeparator(chars[start - 1]) && (start === 1 || !isLetter(chars[start - 2]))) start -= 1;
    let end = last;
    if (end + 1 < chars.length && isSeparator(chars[end + 1]) && (end + 2 >= chars.length || !isLetter(chars[end + 2]))) end += 1;
    let suffixStart = end + 1;
    // Swiss prices write whole francs as "12.-": that dash means no cents, not a minus
    if (end > last && suffixStart < chars.length && chars[suffixStart] === "-") suffixStart += 1;

    const negative = readSign(chars.slice(0, start), chars.slice(suffixStart));
    if (negative !== false) return null;
    return readMagnitude(chars.slice(start, end + 1), digits, separators, String(text).includes("\u066B"));
  }

  // "15", "12.5", "12,5" or "18%" percent in basis points, from 0 to 100 percent, or null. Digits from
  // other scripts and the Arabic marks read as they do in an amount.
  function parsePercent(text) {
    const cleaned = normalize(text, ENGLISH).join("").trim().replace(",", ".").replace(/%$/, "").trim();
    if (cleaned === "") return 0;
    if (!/^\d{1,3}(\.\d{0,2})?$/.test(cleaned)) return null;
    const [whole, fraction = ""] = cleaned.split(".");
    const points = Number(whole) * 100 + Number((fraction + "00").slice(0, 2));
    return points <= 10000 ? points : null;
  }

  // Reads a typed amount for a calculator. Gives { value } in minor units, or { value: null, problem } in the
  // calculators' words: what to enter when it's empty and needed, that it's too large past MAX_MINOR (a
  // billion), that the currency has no decimals, or else to check it. `what` names the field, as in "the
  // amount for Cabin". An empty amount that isn't needed is 0.
  const NO_DECIMALS = { JPY: "Yen" };
  function readMoney(text, digits, currency, what, required) {
    const typed = String(text).trim();
    if (typed === "") return required ? { value: null, problem: `Enter ${what}.` } : { value: 0 };
    const value = parseMinor(typed, digits);
    if (value !== null) return { value };
    if (digits < 2 && parseMinor(typed, 2) !== null) {
      return { value: null, problem: `${NO_DECIMALS[currency] || "This currency"} has no decimals.` };
    }
    // digits from other scripts count as well, so a long amount in any of them is called too large
    const body = normalize(typed, readerSeparators).join("").replace(/[^\d.,]/g, "");
    const point = /[.,]\d{1,2}$/.test(body) ? Math.max(body.lastIndexOf("."), body.lastIndexOf(",")) : body.length;
    const whole = body.slice(0, point).replace(/\D/g, "");
    if (whole !== "" && Number(whole) * 10 ** digits >= MAX_MINOR) return { value: null, problem: "That amount is too large." };
    return { value: null, problem: `Check ${what}.` };
  }

  // What an amount field shows when it's empty: no decimals for a currency without them
  const zero = (digits) => (digits > 0 ? `0.${"0".repeat(digits)}` : "0");

  root.SpltMoney = { parseMinor, parsePercent, readMoney, zero, separatorsFor, MAX_MINOR, ENGLISH };
})(typeof globalThis === "object" ? globalThis : this);
