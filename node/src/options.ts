// The checks of an options object that session.ts, credentials.ts and
// files.ts share: an object, or undefined, holding no key the call does not
// take. A wrong type is a TypeError, before the library is called.

/** The keys of `value`, an options object or undefined, checked against `known`. */
export function optionsOf(what: string, value: unknown, known: readonly string[]): Record<string, unknown> {
  if (value === undefined) {
    return {};
  }
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(`${what} must be an object`);
  }
  for (const key of Object.keys(value)) {
    if (!known.includes(key)) {
      throw new TypeError(`${what} has no option ${JSON.stringify(key)}; its options are ${known.join(", ")}`);
    }
  }
  return value as Record<string, unknown>;
}
