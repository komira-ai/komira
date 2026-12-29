// The temporal functions of a lazy frame's expressions: `Expr.dt`'s
// `year`, `month`, `day`, `truncate`, `epoch`, `totalDays` and `totalSeconds`, the difference of two
// Dates or two Datetimes, and the reading of text that `Expr.str`'s
// `toDate`, `toDatetime` and `strptime` do: komira's polars-shaped Python
// frame's (python/komira/pl/_dt.py and python/komira/_dates.py), rule for
// rule.
//
// The engine has no arithmetic over a date, a timestamp or a duration, and
// no parse of text into one. It has the casts between each of them and
// int64 (a date is a count of days, a timestamp and a duration a count of
// ticks of their unit), arithmetic on int64, CASE, comparisons and regular
// expressions, and every function here is built of those:
//
// - `truncate("1d" | "1w" | "1mo")` is the engine's `date_trunc` to the day,
//   the Monday that starts the ISO week, or the first day of the month, of
//   the input's type; a multiple or another unit is refused naming it;
// - `year()`, `month()` and `day()` are the engine's extract, cast to an
//   Int32 (polars gives the month and the day as an Int8, to which the engine
//   has no cast);
// - `epoch(unit)` is the count of "ns", "us", "ms" or "s" since the Unix
//   epoch, an Int64 rounded toward minus infinity, or of whole days ("d"), an
//   Int32;
// - `totalDays()` and `totalSeconds()` of a Duration are Int64, truncated
//   toward zero; `fractional` gives the Float64 length;
// - `a.minus(b)` of two Dates is a Duration('us'), of two Datetimes of one
//   unit a Duration of that unit, either side a literal (`date(...)`, a
//   JavaScript Date). A TypeScript frame has no duration literals, so any
//   other operator with a date or a time in it is refused by name;
// - the text functions read a format of `%Y %m %d %H %M %S %.f %%` and other
//   text as it is, or ISO 8601 without one: one `regexp_extract` per field,
//   each cast to int64, the calendar checks (a month of 1 to 12, a day the
//   month has, an hour to 23, a minute and a second to 59) and Hinnant's
//   days_from_civil with the year moved one 400-year era on, so that every
//   division it makes is of a number that is not negative. Under `strict` a
//   text that does not match fails the query: the plan has no node that
//   raises, so the refusal is a strict cast to BIGINT of a CASE that is '0'
//   for a row that is fine and the message for one that is not.
//
// `floorDiv` and `truncDiv` divide by a positive constant. The column
// executor truncates an integer division and the scalar interpreter floors
// it, so each corrects the quotient by the sign of the remainder, which
// gives one answer under either rule.

import { UnsupportedOperation } from "./errors.ts";
import { arith, boolOp, cast, compare, extract, litNode, regexp, unary, when, type ExtractUnit, type Node, type TimeUnit } from "./plan_tree.ts";
import type { Expr } from "./expr.ts";
import { optionsOf } from "./options.ts";
import type { Scope } from "./scope.ts";
import type { Wrap } from "./text.ts";
import type { Parts } from "./window.ts";

/** The ticks of one second in each unit. */
const TICKS: Readonly<Record<TimeUnit, bigint>> = { s: 1n, ms: 1_000n, us: 1_000_000n, ns: 1_000_000_000n };
const DAY_SECONDS = 86_400n;

const n = (k: bigint): Node => litNode(k);

const timestampUnit = (dtype: string): TimeUnit | null => (dtype.startsWith("timestamp_") ? (dtype.slice(10) as TimeUnit) : null);
const durationUnit = (dtype: string): TimeUnit | null => (dtype.startsWith("duration_") ? (dtype.slice(9) as TimeUnit) : null);

const scale = (node: Node, factor: bigint): Node => (factor === 1n ? node : arith("mul", node, n(factor)));

/** A timestamp or a duration as its int64 count: the count itself where `asTimestamp` or `asDuration` made it. */
function count(node: Node): Node {
  if (node.k === "cast" && (node.target.startsWith("timestamp_") || node.target.startsWith("duration_"))) {
    return node.child;
  }
  return cast(node, "int64");
}

/** `node`, a date32, a timestamp or a duration, as an int64 count of `unit` ticks since the epoch (a duration: of its length); `unit` is its own or finer. */
function ticks(node: Node, dtype: string, unit: TimeUnit): Node {
  if (dtype === "date32") {
    return scale(cast(node, "int64"), DAY_SECONDS * TICKS[unit]);
  }
  const own = (timestampUnit(dtype) ?? durationUnit(dtype)) as TimeUnit;
  return scale(count(node), TICKS[unit] / TICKS[own]);
}

/** `a // k` rounded toward minus infinity, for a constant `k` > 0. */
function floorDiv(a: Node, k: bigint): Node {
  const q = arith("div", a, n(k));
  const r = arith("mod", a, n(k));
  return when([[compare("lt", r, n(0n)), arith("sub", q, n(1n))]], q);
}

/** `a / k` rounded toward zero, for a constant `k` > 0. */
function truncDiv(a: Node, k: bigint): Node {
  const q = floorDiv(a, k);
  const inexact = boolOp("and", compare("lt", a, n(0n)), compare("ne", arith("mul", q, n(k)), a));
  return when([[inexact, arith("add", q, n(1n))]], q);
}

const asTimestamp = (c: Node, unit: TimeUnit): Node => cast(c, `timestamp_${unit}`);
const asDuration = (c: Node, unit: TimeUnit): Node => cast(c, `duration_${unit}`);
const asDate = (days: Node): Node => cast(cast(days, "int32"), "date32");

// ---- dt ------------------------------------------------------------------------------

const EVERY: Readonly<Record<string, ExtractUnit>> = { "1d": "trunc_day", "1w": "trunc_week", "1mo": "trunc_month" };
const LISTED = "'1d', '1w' or '1mo'";

/** The engine's unit of the duration `every`, or the refusal naming it. */
function truncateUnit(every: unknown): ExtractUnit {
  if (typeof every !== "string") {
    throw new TypeError(`dt.truncate: every must be a duration string such as '1w', not ${typeof every}`);
  }
  const unit = EVERY[every];
  if (unit !== undefined) {
    return unit;
  }
  if (/^\d+(d|w|mo)$/.test(every)) {
    throw new UnsupportedOperation(
      `dt.truncate: every='${every}' is a multiple of a unit, and the plan cuts to one whole day, week or month: use ${LISTED}`,
    );
  }
  throw new UnsupportedOperation(`dt.truncate: every='${every}' is not a duration this release truncates to: use ${LISTED}`);
}

/** The type of a Date or Datetime operand with no time zone, or the refusal. */
function needTemporal(verb: string, node: Node, scope: Scope): string {
  const found = scope.arrowType(node);
  if (found !== "date32" && timestampUnit(found) === null) {
    throw new TypeError(`${verb} needs a Date or a Datetime expression, and this one is of type ${found}`);
  }
  const zone = scope.zone(node);
  if (zone !== "") {
    throw new UnsupportedOperation(`${verb} of a Datetime with the time zone ${zone} is not supported`);
  }
  return found;
}

/** `node` truncated to `unit`. */
function truncated(node: Node, scope: Scope, unit: ExtractUnit): Node {
  const found = scope.arrowType(node);
  if (found !== "date32" && timestampUnit(found) === null) {
    throw new TypeError(`dt.truncate needs a Date or a Datetime expression, and this one is of type ${found}`);
  }
  const zone = scope.zone(node);
  if (zone !== "") {
    throw new UnsupportedOperation(
      `dt.truncate of a Datetime with the time zone ${zone} is not supported: polars truncates it by the local day, which the plan does not compute`,
    );
  }
  return extract(unit, node);
}

/** The units `epoch` counts in. */
const EPOCH_UNITS = ["ns", "us", "ms", "s", "d"] as const;
/** A unit `epoch` counts in. */
export type EpochUnit = (typeof EPOCH_UNITS)[number];
/** The refusal of a unit `epoch` does not count in. */
const epochRefusal = (unit: unknown): UnsupportedOperation =>
  new UnsupportedOperation(`dt.epoch: timeUnit ${JSON.stringify(unit)} is not one of 'ns', 'us', 'ms', 's' or 'd'`);

/** The count of `unit` since the epoch of a Date or a Datetime. */
function epoch(node: Node, scope: Scope, unit: EpochUnit): Node {
  const found = needTemporal("dt.epoch", node, scope);
  if (found === "date32") {
    return unit === "d" ? cast(node, "int32") : ticks(node, found, unit);
  }
  const own = timestampUnit(found) as TimeUnit;
  if (unit === "d") {
    return cast(floorDiv(cast(node, "int64"), DAY_SECONDS * TICKS[own]), "int32");
  }
  if (TICKS[unit] >= TICKS[own]) {
    return ticks(node, found, unit);
  }
  return floorDiv(cast(node, "int64"), TICKS[own] / TICKS[unit]);
}

/** The whole (or, `fractional`, the Float64) days or seconds of a Duration: `seconds` is the seconds of the unit counted. */
function total(node: Node, scope: Scope, verb: string, seconds: bigint, fractional: boolean): Node {
  const found = scope.arrowType(node);
  const unit = durationUnit(found);
  if (unit === null) {
    throw new TypeError(`${verb} needs a Duration expression, and this one is of type ${found}`);
  }
  const c = ticks(node, found, unit);
  const per = seconds * TICKS[unit];
  return fractional ? arith("div", cast(c, "float64"), litNode({ float: Number(per) })) : truncDiv(c, per);
}


function polarsType(found: string): string {
  if (found === "date32") {
    return "Date";
  }
  const t = timestampUnit(found);
  if (t !== null) {
    return `Datetime('${t}')`;
  }
  const d = durationUnit(found);
  return d === null ? found : `Duration('${d}')`;
}

const isTemporal = (t: string): boolean => t === "date32" || timestampUnit(t) !== null || durationUnit(t) !== null;
const article = (word: string): string => (/^[aeio]/i.test(word) ? "an" : "a");
const SYMBOL: Readonly<Record<string, string>> = { add: "+", sub: "-", mul: "*", div: "/", mod: "%" };

/**
 * The type of an operand: '' for a literal with no date or time in it.
 */
function operandType(node: Node, scope: Scope): string {
  if (node.k !== "lit") {
    return scope.arrowType(node);
  }
  const v = node.value;
  if (typeof v !== "object" || v === null || "float" in v) {
    return "";
  }
  return "days" in v ? "date32" : "timestamp_us";
}

/** `node`, of the type `dtype`, as an int64 count of `unit` ticks since the epoch; a literal is counted here. */
function point(node: Node, dtype: string, unit: TimeUnit): Node {
  if (node.k !== "lit") {
    return ticks(node, dtype, unit);
  }
  const v = node.value as { days: number } | { micros: bigint };
  if ("days" in v) {
    return n(BigInt(v.days) * DAY_SECONDS * TICKS[unit]);
  }
  const scaled = v.micros * TICKS[unit];
  if (scaled % TICKS.us !== 0n) {
    throw new UnsupportedOperation(`Datetime('${unit}') - a Datetime literal that is not a whole number of its ticks is not supported`);
  }
  return n(scaled / TICKS.us);
}

/**
 * `a <op> b` when either side is a Date, a Datetime or a Duration: the
 * difference of two Dates or two Datetimes of one unit; null when neither
 * side is temporal, for the numeric operators to build.
 */
export function temporalArith(op: string, a: Node, b: Node, scope: Scope): Node | null {
  const ta = operandType(a, scope);
  const tb = operandType(b, scope);
  if (!isTemporal(ta) && !isTemporal(tb)) {
    return null;
  }
  for (const node of [a, b]) {
    const zone = node.k === "lit" ? "" : scope.zone(node);
    if (zone !== "") {
      throw new UnsupportedOperation(
        `${SYMBOL[op] as string} of a Datetime with the time zone ${zone} is not supported: a komira Datetime is computed without a time zone`,
      );
    }
  }
  if (op === "sub" && ta === "date32" && tb === "date32") {
    return asDuration(arith("sub", point(a, ta, "us"), point(b, tb, "us")), "us");
  }
  const ua = timestampUnit(ta);
  const ub = timestampUnit(tb);
  if (op === "sub" && ua !== null && ub !== null) {
    const unit = a.k === "lit" ? ub : ua;
    if (a.k !== "lit" && b.k !== "lit" && ua !== ub) {
      throw new UnsupportedOperation(
        `${polarsType(ta)} - ${polarsType(tb)} is not supported: the two Datetimes have different units; cast one to the other's unit first`,
      );
    }
    return asDuration(arith("sub", point(a, ta, unit), point(b, tb, unit)), unit);
  }
  const describe = (t: string): string => {
    if (t === "") {
      return "a literal";
    }
    const name = polarsType(t);
    return `${article(name)} ${name}`;
  };
  throw new UnsupportedOperation(
    `${describe(ta)} ${SYMBOL[op] as string} ${describe(tb)} is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration`,
  );
}

// ---- reading text -----------------------------------------------------------------------

type Token = readonly ["lit", string] | readonly ["field", string, string] | readonly ["frac", string];

const FIELDS: Readonly<Record<string, string>> = { "%Y": "year", "%m": "month", "%d": "day", "%H": "hour", "%M": "minute", "%S": "second" };
const SHORT = "[0-9]{1,2}";
const TWO = "[0-9]{2}";
const DEFAULTS: readonly (readonly [string, bigint])[] = [
  ["year", 1900n],
  ["month", 1n],
  ["day", 1n],
  ["hour", 0n],
  ["minute", 0n],
  ["second", 0n],
];
const TIME_FIELDS: ReadonlySet<string> = new Set(["hour", "minute", "second"]);
const FRACTION_DIGITS = 6;
const ISO_TEXT = "ISO 8601 (YYYY-MM-DD, then optionally T or a space and HH:MM:SS[.ffffff])";
const ISO_DATE_TEXT = "ISO 8601 (YYYY-MM-DD)";

/** The characters Python's `re.escape` escapes, which the Python frame's formats escape. */
const SPECIAL = new Set(" #$&()*+-.?[\\]^{|}~\t\n\r\v\f");

/** The regex of the one character `ch`, as Python's `re.escape` writes it. */
const escapeChar = (ch: string): string => (SPECIAL.has(ch) ? "\\" + ch : ch);

/** The tokens of a strftime-style format, or the refusal naming the first directive this release does not read. */
function formatTokens(fmt: string, verb: string): Token[] {
  const tokens: Token[] = [];
  const seen = new Set<string>();
  let i = 0;
  while (i < fmt.length) {
    const ch = fmt[i] as string;
    if (ch !== "%") {
      tokens.push(["lit", escapeChar(ch)]);
      i += 1;
      continue;
    }
    let directive: string;
    let token: Token;
    if (fmt.startsWith("%.f", i)) {
      directive = "%.f";
      token = ["frac", "\\."];
    } else {
      directive = fmt.slice(i, i + 2);
      if (directive === "%%") {
        tokens.push(["lit", "%"]);
        i += 2;
        continue;
      }
      const name = FIELDS[directive];
      if (name === undefined) {
        const shown = directive.length === 2 ? directive : "a lone %";
        throw new UnsupportedOperation(
          `${verb}: the format directive ${shown} is not supported: a format reads %Y, %m, %d, %H, %M, %S, %.f and %%, and other text as it is`,
        );
      }
      token = ["field", name, name === "year" ? "[0-9]{4}" : SHORT];
    }
    if (seen.has(directive)) {
      throw new UnsupportedOperation(`${verb}: the format names ${directive} twice`);
    }
    seen.add(directive);
    tokens.push(token);
    i += directive.length;
  }
  return tokens;
}

function isoTokens(withTime: boolean): Token[] {
  const date: Token[] = [["field", "year", "[0-9]{4}"], ["lit", "-"], ["field", "month", TWO], ["lit", "-"], ["field", "day", TWO]];
  if (!withTime) {
    return date;
  }
  return [
    ...date,
    ["lit", "(?:[T ]"],
    ["field", "hour", TWO],
    ["lit", ":"],
    ["field", "minute", TWO],
    ["lit", ":"],
    ["field", "second", TWO],
    ["lit", "(?:"],
    ["frac", "\\."],
    ["lit", ")?)?"],
  ];
}

/** The regex of `tokens` with one capturing group: the field `capture`, or digit `digit` (1 to 6) of the fraction; none when both are unset. */
function pattern(tokens: readonly Token[], capture: string | null = null, digit = 0): string {
  return tokens
    .map((t) => {
      if (t[0] === "lit") {
        return t[1];
      }
      if (t[0] === "field") {
        return t[1] === capture ? `(${t[2]})` : t[2];
      }
      if (digit > 0) {
        return `${t[1]}[0-9]{${digit - 1}}([0-9])[0-9]{0,${FRACTION_DIGITS - digit}}`;
      }
      return `${t[1]}[0-9]{1,${FRACTION_DIGITS}}`;
    })
    .join("");
}

const numberOf = (child: Node, p: string): Node => cast(regexp("extract", child, "^" + p + "$", "", "", 1), "int64", true);
const orZero = (node: Node): Node => when([[unary("is_null", node), n(0n)]], node);
const outside = (node: Node, low: bigint, high: bigint): Node => boolOp("or", compare("lt", node, n(low)), compare("gt", node, n(high)));
const modIs = (node: Node, k: bigint, op: "eq" | "ne"): Node => compare(op, arith("mod", node, n(k)), n(0n));

/** The sum of `nodes` as a balanced tree, so that it nests as the logarithm of its length. */
function sum(nodes: Node[]): Node {
  let level = nodes;
  while (level.length > 1) {
    const pairs: Node[] = [];
    for (let i = 0; i + 1 < level.length; i += 2) {
      pairs.push(arith("add", level[i] as Node, level[i + 1] as Node));
    }
    level = [...pairs, ...level.slice(pairs.length * 2)];
  }
  return level[0] as Node;
}

/** The predicates that each find a day the month does not have. */
function notADay(year: Node, month: Node, day: Node): Node[] {
  const february = compare("eq", month, n(2n));
  const common = boolOp("or", modIs(year, 4n, "ne"), boolOp("and", modIs(year, 100n, "eq"), modIs(year, 400n, "ne")));
  const thirty = [4n, 6n, 9n, 11n].map((m) => compare("eq", month, n(m)));
  const shortMonth = thirty.slice(1).reduce((acc, c) => boolOp("or", acc, c), thirty[0] as Node);
  return [
    compare("lt", day, n(1n)),
    compare("gt", day, n(31n)),
    boolOp("and", shortMonth, compare("gt", day, n(30n))),
    boolOp("and", february, compare("gt", day, n(29n))),
    boolOp("and", boolOp("and", february, compare("eq", day, n(29n))), common),
  ];
}

/** Terms whose sum is `perDay` times the days since the epoch: Hinnant's days_from_civil on the year plus 400. */
function civilTerms(year: Node, month: Node, day: Node, perDay: bigint): Node[] {
  const op = (o: "add" | "div" | "mod" | "mul", a: Node, k: bigint): Node => arith(o, a, n(k));
  const shifted = arith("add", op("add", year, 399n), op("div", op("add", month, 9n), 12n));
  const era = op("div", shifted, 400n);
  const yoe = op("mod", shifted, 400n);
  const mp = op("mod", op("add", month, 9n), 12n);
  const days: [Node, bigint][] = [
    [era, 146_097n],
    [yoe, 365n],
    [op("div", yoe, 4n), 1n],
    [op("div", yoe, 100n), -1n],
    [op("div", op("add", op("mul", mp, 153n), 2n), 5n), 1n],
    [day, 1n],
  ];
  return [...days.map(([t, k]) => (k * perDay !== 1n ? op("mul", t, k * perDay) : t)), n(-(1n + 719_468n + 146_097n) * perDay)];
}

/**
 * The text column `child` read by `fmt` (null: ISO 8601) as an int64 count of
 * days (`toDate`) or microseconds since the epoch. A strict read's error, which
 * the plan carries, names the verb as komira.pl spells it (`guard`), so the
 * same program in either language is the same plan.
 */
function parse(child: Node, fmt: string | null, toDate: boolean, strict: boolean, verb: string, guard: string): Node {
  const tokens = fmt === null ? isoTokens(!toDate) : formatTokens(fmt, verb);
  const shown = fmt === null ? (toDate ? ISO_DATE_TEXT : ISO_TEXT) : pyRepr(fmt);
  const names = new Set(tokens.filter((t) => t[0] === "field").map((t) => t[1]));
  const hasFraction = tokens.some((t) => t[0] === "frac");
  if (toDate && ([...names].some((x) => TIME_FIELDS.has(x)) || hasFraction)) {
    throw new UnsupportedOperation(`${verb} reads a date, and the format ${shown} names a time of day`);
  }
  const value = new Map<string, Node>();
  for (const [name, dflt] of DEFAULTS) {
    if (names.has(name)) {
      const num = numberOf(child, pattern(tokens, name));
      value.set(name, TIME_FIELDS.has(name) ? orZero(num) : num);
    } else {
      value.set(name, n(dflt));
    }
  }
  const get = (name: string): Node => value.get(name) as Node;
  const bad: Node[] = [unary("not", regexp("full_match", child, pattern(tokens)))];
  for (const [name, low, high] of [
    ["month", 1n, 12n],
    ["hour", 0n, 23n],
    ["minute", 0n, 59n],
    ["second", 0n, 59n],
  ] as const) {
    if (names.has(name)) {
      bad.push(outside(get(name), low, high));
    }
  }
  if (names.has("day")) {
    bad.push(...notADay(get("year"), get("month"), get("day")));
  }
  const perDay = toDate ? 1n : DAY_SECONDS * TICKS.us;
  const terms = civilTerms(get("year"), get("month"), get("day"), perDay);
  if (!toDate) {
    for (const [name, seconds] of [
      ["hour", 3_600n],
      ["minute", 60n],
      ["second", 1n],
    ] as const) {
      if (names.has(name)) {
        terms.push(arith("mul", get(name), n(seconds * TICKS.us)));
      }
    }
    if (hasFraction) {
      for (let digit = 1; digit <= FRACTION_DIGITS; digit += 1) {
        terms.push(arith("mul", orZero(numberOf(child, pattern(tokens, null, digit))), n(10n ** BigInt(FRACTION_DIGITS - digit))));
      }
    }
  }
  const c = sum(terms);
  const missing = unary("is_null", child);
  const nullCount = cast(litNode(null), "int64");
  if (strict) {
    const message = `${guard}: a value does not match the format ${shown}, or names a day or a time that does not exist`;
    const checked = arith("add", c, cast(when(bad.map((b) => [b, litNode(message)] as const), litNode("0")), "int64"));
    return when([[missing, nullCount]], checked);
  }
  return when([[missing, nullCount], ...bad.map((b) => [b, nullCount] as const)], c);
}

/** Python's `repr` of a str, as the Python frame's message quotes a format. */
function pyRepr(text: string): string {
  const quote = text.includes("'") && !text.includes('"') ? '"' : "'";
  const body = [...text]
    .map((ch) => {
      if (ch === "\\") {
        return "\\\\";
      }
      if (ch === quote) {
        return "\\" + ch;
      }
      const named: Record<string, string> = { "\n": "\\n", "\r": "\\r", "\t": "\\t" };
      if (named[ch] !== undefined) {
        return named[ch];
      }
      const code = ch.codePointAt(0) as number;
      if (code < 0x20 || code === 0x7f) {
        return "\\x" + code.toString(16).padStart(2, "0");
      }
      return ch;
    })
    .join("");
  return quote + body + quote;
}

/** The units a Datetime is read in. */
export type DatetimeUnit = "ms" | "us" | "ns";

/** The text column `node` read by `fmt` as a Date (`unit` null) or a Datetime of `unit`; `guard` is the verb's komira.pl name. */
export function parsed(verb: string, guard: string, node: Node, scope: Scope, fmt: string | null, unit: DatetimeUnit | null, strict: boolean): Node {
  const found = scope.arrowType(node);
  if (found !== "string" && found !== "large_string") {
    throw new TypeError(`${verb} needs a String expression, and this one is of type ${found}`);
  }
  if (node.k !== "col") {
    throw new UnsupportedOperation(
      `${verb} reads a column of text, and this is an expression: add it as a column with withColumns first, then parse that column`,
    );
  }
  const c = parse(node, fmt, unit === null, strict, verb, guard);
  if (unit === null) {
    return asDate(c);
  }
  if (unit === "ms") {
    return asTimestamp(floorDiv(c, 1_000n), "ms");
  }
  return unit === "ns" ? asTimestamp(arith("mul", c, n(1_000n)), "ns") : asTimestamp(c, "us");
}

// ---- the namespace ----------------------------------------------------------------------

let makeDt: (parts: Parts, wrap: Wrap) => ExprDateTimeNameSpace;

/** The temporal functions of an Expr, as `expr.dt` (nodejs-polars: `expr.date`). */
export class ExprDateTimeNameSpace {
  readonly #parts: Parts;
  readonly #wrap: Wrap;

  static {
    makeDt = (parts, wrap) => new ExprDateTimeNameSpace(parts, wrap);
  }

  private constructor(parts: Parts, wrap: Wrap) {
    this.#parts = parts;
    this.#wrap = wrap;
  }

  #unary(build: (a: Node, s: Scope) => Node): Expr {
    const { lower, name, hasAgg } = this.#parts;
    return this.#wrap((s) => build(lower(s), s), name, hasAgg);
  }

  /** The year of a Date or a Datetime, an Int32. */
  year(): Expr {
    return this.#part("year");
  }

  /** The month, 1 to 12, of a Date or a Datetime, an Int32 (polars: Int8). */
  month(): Expr {
    return this.#part("month");
  }

  /** The day of the month, 1 to 31, of a Date or a Datetime, an Int32 (polars: Int8). */
  day(): Expr {
    return this.#part("day");
  }

  #part(unit: "year" | "month" | "day"): Expr {
    return this.#unary((a, s) => {
      needTemporal(`dt.${unit}`, a, s);
      return cast(extract(unit, a), "int32");
    });
  }

  /**
   * Each value cut down to the start of its day ("1d"), its week from Monday
   * ("1w") or its month ("1mo"), of the input's type: a Date stays a Date
   * and a Datetime keeps its unit.
   */
  truncate(every: "1d" | "1w" | "1mo"): Expr {
    const unit = truncateUnit(every);
    return this.#unary((a, s) => truncated(a, s, unit));
  }

  /**
   * The count of `timeUnit` ("ns", "us", "ms" or "s"; "us" when undefined)
   * since the Unix epoch, an Int64 rounded toward minus infinity, or of whole
   * days ("d"), an Int32, of a Date or a Datetime.
   */
  epoch(timeUnit: EpochUnit = "us"): Expr {
    if (!(EPOCH_UNITS as readonly unknown[]).includes(timeUnit)) {
      throw epochRefusal(timeUnit);
    }
    return this.#unary((a, s) => epoch(a, s, timeUnit));
  }

  #total(verb: string, seconds: bigint, fractional: unknown): Expr {
    const f = typeof fractional === "object" && fractional !== null ? optionsOf(`the ${verb} options`, fractional, ["fractional"])["fractional"] : fractional;
    if (f !== undefined && typeof f !== "boolean") {
      throw new TypeError(`${verb}: fractional must be a boolean`);
    }
    return this.#unary((a, s) => total(a, s, verb, seconds, f === true));
  }

  /** The whole days of a Duration, an Int64 truncated toward zero; the Float64 length in days with `fractional`. */
  totalDays(fractional?: boolean | { readonly fractional?: boolean | undefined }): Expr {
    return this.#total("dt.totalDays", DAY_SECONDS, fractional);
  }

  /** The whole seconds of a Duration, an Int64 truncated toward zero; the Float64 length in seconds with `fractional`. */
  totalSeconds(fractional?: boolean | { readonly fractional?: boolean | undefined }): Expr {
    return this.#total("dt.totalSeconds", 1n, fractional);
  }
}

/** The temporal namespace of the Expr whose parts are `parts`. */
export function dateNamespace(parts: Parts, wrap: Wrap): ExprDateTimeNameSpace {
  return makeDt(parts, wrap);
}
