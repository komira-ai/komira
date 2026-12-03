// A reader for the JSON the protocol and answers.json write: standard JSON
// plus the bare words NaN, Infinity and -Infinity as numbers. An integer too
// large for a double is a bigint; any number with a point or an exponent is a
// double.

class Reader {
  readonly #text: string;
  #at = 0;

  constructor(text: string) {
    this.#text = text;
  }

  fail(what: string): never {
    throw new SyntaxError(`${what} at offset ${this.#at}`);
  }

  #space(): void {
    while (" \t\r\n".includes(this.#text[this.#at] ?? "x")) {
      this.#at++;
    }
  }

  #word(word: string, value: unknown): unknown {
    if (!this.#text.startsWith(word, this.#at)) {
      return this.fail(`expected ${word}`);
    }
    this.#at += word.length;
    return value;
  }

  value(): unknown {
    this.#space();
    const c = this.#text[this.#at];
    if (c === "{") {
      return this.#object();
    }
    if (c === "[") {
      return this.#array();
    }
    if (c === '"') {
      return this.#string();
    }
    if (c === "t") {
      return this.#word("true", true);
    }
    if (c === "f") {
      return this.#word("false", false);
    }
    if (c === "n") {
      return this.#word("null", null);
    }
    if (c === "N") {
      return this.#word("NaN", NaN);
    }
    if (c === "I") {
      return this.#word("Infinity", Infinity);
    }
    if (c === "-" && this.#text.startsWith("-Infinity", this.#at)) {
      return this.#word("-Infinity", -Infinity);
    }
    return this.#number();
  }

  #number(): number | bigint {
    const match = /^-?\d+(\.\d+)?([eE][+-]?\d+)?/.exec(this.#text.slice(this.#at));
    if (match === null) {
      return this.fail("expected a value");
    }
    this.#at += match[0].length;
    if (match[1] === undefined && match[2] === undefined) {
      const big = BigInt(match[0]);
      return big >= BigInt(Number.MIN_SAFE_INTEGER) && big <= BigInt(Number.MAX_SAFE_INTEGER) ? Number(big) : big;
    }
    return Number(match[0]);
  }

  #string(): string {
    const start = this.#at;
    this.#at++;
    while (this.#text[this.#at] !== '"') {
      if (this.#at >= this.#text.length) {
        return this.fail("unterminated string");
      }
      this.#at += this.#text[this.#at] === "\\" ? 2 : 1;
    }
    this.#at++;
    return JSON.parse(this.#text.slice(start, this.#at)) as string;
  }

  #array(): unknown[] {
    this.#at++;
    const items: unknown[] = [];
    this.#space();
    if (this.#text[this.#at] === "]") {
      this.#at++;
      return items;
    }
    for (;;) {
      items.push(this.value());
      this.#space();
      const c = this.#text[this.#at++];
      if (c === "]") {
        return items;
      }
      if (c !== ",") {
        return this.fail("expected , or ]");
      }
    }
  }

  #object(): Record<string, unknown> {
    this.#at++;
    const fields: Record<string, unknown> = {};
    this.#space();
    if (this.#text[this.#at] === "}") {
      this.#at++;
      return fields;
    }
    for (;;) {
      this.#space();
      if (this.#text[this.#at] !== '"') {
        return this.fail("expected a key");
      }
      const key = this.#string();
      this.#space();
      if (this.#text[this.#at++] !== ":") {
        return this.fail("expected :");
      }
      fields[key] = this.value();
      this.#space();
      const c = this.#text[this.#at++];
      if (c === "}") {
        return fields;
      }
      if (c !== ",") {
        return this.fail("expected , or }");
      }
    }
  }

  end(): void {
    this.#space();
    if (this.#at !== this.#text.length) {
      this.fail("text after the value");
    }
  }
}

/** The value `text` holds. */
export function parseJson(text: string): unknown {
  const reader = new Reader(text);
  const value = reader.value();
  reader.end();
  return value;
}
