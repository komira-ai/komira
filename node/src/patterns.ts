// The arguments of the regular expression functions of `Expr.str` as the
// engine takes them. nodejs-polars takes a pattern as a string of Rust's
// regex syntax or as a RegExp, and a replacement that names groups as `$1`
// or `${1}`; the engine's regular expressions are RE2's, whose replacement
// names them `\1`, and it takes a pattern with flags as `(?i)...`.
//
// A replacement naming a group the pattern does not have is empty there in
// polars, where the engine would leave the string as it is, so the groups of
// the pattern are counted here.

import { UnsupportedOperation } from "./errors.ts";

/** The flags of a RegExp a pattern carries; `u` changes nothing, as every pattern reads Unicode text. */
const FLAGS = "ims";

/** The pattern `value` of `verb`: a string as it is, a RegExp as its source under its flags. */
export function patternOf(verb: string, value: unknown): string {
  if (typeof value === "string") {
    return value;
  }
  if (!(value instanceof RegExp)) {
    throw new TypeError(`${verb}: pattern must be a string or a RegExp, not ${value === null ? "null" : typeof value}`);
  }
  const flags = [...value.flags].filter((f) => f !== "u");
  for (const f of flags) {
    if (!FLAGS.includes(f)) {
      throw new UnsupportedOperation(`${verb}: the flag '${f}' of a RegExp is not supported; the flags i, m, s and u are`);
    }
  }
  // A RegExp's source escapes each `/`, which is no escape of the engine's.
  const source = value.source.replace(/\\(.)/gs, (pair, ch: string) => (ch === "/" ? "/" : pair));
  return flags.length === 0 ? source : `(?${flags.join("")})${source}`;
}

// An escaped character, a bracketed class (its first `]` a member, a class
// such as [:alpha:] inside it whole), or an opening parenthesis: a capturing
// one when nothing but a name follows.
const PIECE = /\\.|\[\^?\]?(?:\[:\^?\w+:\]|\\.|[^\]\\])*\]|\((?:\?P?<(?![=!])|(\?))?/gs;

/** The number of capturing groups of `pattern`. */
export function groupCount(pattern: string): number {
  return [...pattern.matchAll(PIECE)].filter((m) => m[0].startsWith("(") && m[1] === undefined).length;
}

/** The highest group a replacement or an extract of the engine names. */
export const MAX_GROUP = 9;

/** The text `text` in a replacement of the engine's. */
export const literalTemplate = (text: string): string => text.replaceAll("\\", "\\\\");

/** The replacement `value` of `pattern`, whose groups it names as `$1` or `${1}` and a dollar sign as `$$`, as the engine's. */
export function templateOf(verb: string, value: string, pattern: string): string {
  const groups = groupCount(pattern);
  return literalTemplate(value).replace(/\$(?:\$|(\w+)|\{([^}]*)\})/g, (whole, bare: string | undefined, braced: string | undefined) => {
    if (whole === "$$") {
      return "$";
    }
    const name = (bare ?? braced) as string;
    if (!/^[0-9]$/.test(name)) {
      throw new UnsupportedOperation(`${verb}: the group $${name} of the replacement is not supported; name a group by its number, 0 to ${MAX_GROUP}`);
    }
    return Number(name) > groups ? "" : `\\${name}`;
  });
}
