// `Expr.str`, the string functions of a lazy frame's expressions:
// komira's polars-shaped Python frame's (python/komira/pl/_expr.py,
// `ExprStringNameSpace`, and python/komira/_text.py), rule for rule.
//
// - `toLowerCase`, `toUpperCase` and `lenChars` are the engine's string
//   functions; `lenChars` is an Int64 (polars: UInt32);
// - `startsWith`, `endsWith` and `contains` test against literal text; a
//   regular expression pattern for `contains` is refused;
// - `stripChars`, `stripCharsStart` and `stripCharsEnd` remove each run of
//   the given characters, or of Unicode's White_Space when none are given
//   (the characters polars strips), at either end, the start or the end: a
//   regular expression replacement over the characters' literal patterns;
// - `split` is the regular expression split at the separator's literal
//   pattern, a list of strings; an empty separator and `inclusive` are
//   refused;
// - `strptime`, `toDate` and `toDatetime` read text as a Date or a Datetime
//   (dates.ts).

import { castTarget, type DataType } from "./datatypes.ts";
import { parsed, type DatetimeUnit } from "./dates.ts";
import { UnsupportedOperation } from "./errors.ts";
import type { Expr } from "./expr.ts";
import { optionsOf } from "./options.ts";
import { regexp, stringFn, stringOp, type Node } from "./plan_tree.ts";
import type { Scope } from "./scope.ts";
import type { Parts } from "./window.ts";

/** Unicode's White_Space, the characters Rust's `char::is_whitespace` (polars) strips. */
const UNICODE_WHITE_SPACE =
  "\t\n\v\f\r \x85\xa0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000";

/** The characters that mean something in the engine's regular expressions. */
const META = new Set(".^$*+?{}[]\\|()");

/** The regular expression that matches the text `text` itself. */
const literalPattern = (text: string): string => [...text].map((ch) => (META.has(ch) ? "\\" + ch : ch)).join("");

/** `child` with each run of the characters `chars` removed at the start, the end or both; `child` itself when `chars` is empty. */
function strip(child: Node, chars: string, side: "both" | "left" | "right"): Node {
  if (chars === "") {
    return child;
  }
  const run = "(?:" + [...new Set(chars)].map(literalPattern).join("|") + ")+";
  const pattern = side === "both" ? `^${run}|${run}$` : side === "left" ? `^${run}` : `${run}$`;
  return regexp("replace", child, pattern, "", "g");
}

function needText(verb: string, what: string, value: unknown): string {
  if (typeof value !== "string") {
    throw new TypeError(`${verb}: ${what} must be a string, not ${value === null ? "null" : typeof value}`);
  }
  return value;
}

function flag(verb: string, what: string, value: unknown, dflt: boolean): boolean {
  if (value === undefined) {
    return dflt;
  }
  if (typeof value !== "boolean") {
    throw new TypeError(`${verb}: ${what} must be a boolean`);
  }
  return value;
}

/** How a namespace makes an Expr: from a lowering, an output name and whether it holds an aggregate. */
export type Wrap = (lower: (scope: Scope) => Node, name: string, hasAgg: boolean) => Expr;

/** The options `toDate`, `toDatetime` and `strptime` take beside the format. */
export interface ParseOptions {
  /** Whether a text that does not match fails the query (true, the default) or is null. */
  readonly strict?: boolean | undefined;
  /** True: the format matches the whole text, and false is refused. */
  readonly exact?: boolean | undefined;
  /** Changes nothing. */
  readonly cache?: boolean | undefined;
}

/** The options of `toDatetime`. */
export interface ToDatetimeOptions extends ParseOptions {
  /** "ms", "us" (the default) or "ns". */
  readonly timeUnit?: "ms" | "us" | "ns" | undefined;
  /** Refused: a komira Datetime has no time zone. */
  readonly timeZone?: string | undefined;
}

let makeStr: (parts: Parts, wrap: Wrap) => ExprStringNameSpace;

/** The string functions of an Expr, as `expr.str`. */
export class ExprStringNameSpace {
  readonly #parts: Parts;
  readonly #wrap: Wrap;

  static {
    makeStr = (parts, wrap) => new ExprStringNameSpace(parts, wrap);
  }

  private constructor(parts: Parts, wrap: Wrap) {
    this.#parts = parts;
    this.#wrap = wrap;
  }

  #unary(build: (a: Node, s: Scope) => Node): Expr {
    const { lower, name, hasAgg } = this.#parts;
    return this.#wrap((s) => build(lower(s), s), name, hasAgg);
  }

  /** The string in lower case. */
  toLowerCase(): Expr {
    return this.#unary((a) => stringFn("lower", a));
  }

  /** The string in upper case. */
  toUpperCase(): Expr {
    return this.#unary((a) => stringFn("upper", a));
  }

  /** The number of characters, an Int64 (polars: UInt32). */
  lenChars(): Expr {
    return this.#unary((a) => stringFn("length", a));
  }

  /** Whether the string starts with the text `prefix`. */
  startsWith(prefix: string): Expr {
    const text = needText("str.startsWith", "prefix", prefix);
    return this.#unary((a) => stringOp("starts_with", a, text));
  }

  /** Whether the string ends with the text `suffix`. */
  endsWith(suffix: string): Expr {
    const text = needText("str.endsWith", "suffix", suffix);
    return this.#unary((a) => stringOp("ends_with", a, text));
  }

  /** Whether the string contains the text `pattern`. Only `literal` true is supported: a regular expression is not yet. */
  contains(pattern: string, literal?: boolean): Expr {
    const text = needText("str.contains", "pattern", pattern);
    if (!flag("str.contains", "literal", literal, false)) {
      throw new UnsupportedOperation(
        "str.contains: a regular expression pattern is not supported yet; match the text itself with str.contains(pattern, true)",
      );
    }
    return this.#unary((a) => stringOp("contains", a, text));
  }

  #strip(verb: string, characters: unknown, side: "both" | "left" | "right"): Expr {
    const chars = characters === undefined || characters === null ? UNICODE_WHITE_SPACE : needText(verb, "characters", characters);
    return this.#unary((a) => strip(a, chars, side));
  }

  /** The string without the characters of `characters` at either end, or without whitespace (Unicode's White_Space) there when undefined. */
  stripChars(characters?: string): Expr {
    return this.#strip("str.stripChars", characters, "both");
  }

  /** The string without the characters of `characters` at its start, or without whitespace there when undefined. */
  stripCharsStart(characters?: string): Expr {
    return this.#strip("str.stripCharsStart", characters, "left");
  }

  /** The string without the characters of `characters` at its end, or without whitespace there when undefined. */
  stripCharsEnd(characters?: string): Expr {
    return this.#strip("str.stripCharsEnd", characters, "right");
  }

  /** The pieces of the string cut at the text `by`, a list of strings. `inclusive` true and an empty `by` are refused. */
  split(by: string, options?: { readonly inclusive?: boolean | undefined } | boolean): Expr {
    const sep = needText("str.split", "by", by);
    const inclusive = typeof options === "object" && options !== null ? optionsOf("the split options", options, ["inclusive"])["inclusive"] : options;
    if (flag("str.split", "inclusive", inclusive, false)) {
      throw new UnsupportedOperation(
        "str.split(inclusive true) keeps each separator on the piece before it, which this release does not build: split with inclusive false",
      );
    }
    if (sep === "") {
      throw new UnsupportedOperation(
        "str.split: an empty separator splits between characters, which this release does not build: give a separator with a character in it",
      );
    }
    return this.#unary((a) => regexp("split_to_array", a, literalPattern(sep)));
  }

  /** `verb` read as `guard`, its komira.pl name, in the error a strict read's plan carries. */
  #parse(verb: string, guard: string, format: unknown, unit: DatetimeUnit | null, options: Record<string, unknown>): Expr {
    if (format !== undefined && format !== null && typeof format !== "string") {
      throw new TypeError(`${verb}: format must be a string`);
    }
    const strict = flag(verb, "strict", options["strict"], true);
    if (!flag(verb, "exact", options["exact"], true)) {
      throw new UnsupportedOperation(`${verb}: exact false is not supported: the format matches the whole text`);
    }
    flag(verb, "cache", options["cache"], true);
    const fmt = (format as string | null | undefined) ?? null;
    return this.#unary((a, s) => parsed(verb, guard, a, s, fmt, unit, strict));
  }

  /** The text read as a Date by `format` (`%Y %m %d` and other text as it is), or by ISO 8601 (YYYY-MM-DD) when undefined. */
  toDate(format?: string, options?: ParseOptions): Expr {
    return this.#parse("str.toDate", "str.to_date", format, null, optionsOf("the toDate options", options, ["cache", "exact", "strict"]));
  }

  /**
   * The text read as a Datetime of `timeUnit` ("us" when undefined) by
   * `format` (`%Y %m %d %H %M %S %.f` and other text as it is), or by ISO
   * 8601 when undefined.
   */
  toDatetime(format?: string, options?: ToDatetimeOptions): Expr {
    const o = optionsOf("the toDatetime options", options, ["cache", "exact", "strict", "timeUnit", "timeZone"]);
    if (o["timeZone"] !== undefined && o["timeZone"] !== null) {
      throw new UnsupportedOperation(`str.toDatetime: the time zone ${JSON.stringify(o["timeZone"])} is not supported: a komira Datetime has no time zone`);
    }
    const unit = o["timeUnit"] ?? "us";
    if (unit !== "ms" && unit !== "us" && unit !== "ns") {
      throw new UnsupportedOperation(`str.toDatetime: the time unit ${JSON.stringify(unit)} is not one of 'ms', 'us' or 'ns'`);
    }
    return this.#parse("str.toDatetime", "str.to_datetime", format, unit, o);
  }

  /** The text read as `dtype`, `DataType.Date` or a `DataType.Datetime(unit)`, as `toDate` and `toDatetime` read it. */
  strptime(dtype: DataType, format?: string, options?: ParseOptions): Expr {
    const target = castTarget(dtype, "str.strptime");
    const o = optionsOf("the strptime options", options, ["cache", "exact", "strict"]);
    if (target === "date32") {
      return this.#parse("str.strptime", "str.strptime", format, null, o);
    }
    if (target === "timestamp_ms" || target === "timestamp_us" || target === "timestamp_ns") {
      return this.#parse("str.strptime", "str.strptime", format, target.slice(10) as DatetimeUnit, o);
    }
    throw new UnsupportedOperation(`str.strptime: the dtype ${String(dtype)} is not supported: give DataType.Date or DataType.Datetime('ms' | 'us' | 'ns')`);
  }
}

/** The string namespace of the Expr whose parts are `parts`. */
export function stringNamespace(parts: Parts, wrap: Wrap): ExprStringNameSpace {
  return makeStr(parts, wrap);
}
