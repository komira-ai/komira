// The checks of an argument that the modules share: an options object, or
// undefined, holding no key the call does not take, and what a refused
// argument is called. A wrong type is a TypeError, before the library is called.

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

/** What `value` is, for the message of a TypeError that refuses it. */
export function describe(value: unknown): string {
  return value === null ? "null" : Array.isArray(value) ? "a nested array" : typeof value;
}
