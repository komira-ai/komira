// The part of the browser's DOM and globals the site script uses, as the
// names and meanings the browser gives them. A test stands in for them with
// plain objects (fake_dom.ts); no module imports a real `document`.

export interface Evt {
  key?: string;
  ctrlKey?: boolean;
  metaKey?: boolean;
  preventDefault(): void;
}

export interface Elem {
  hidden: boolean;
  value: string;
  textContent: string | null;
  href: string;
  dataset: Record<string, string | undefined>;
  parentElement: Elem | null;
  addEventListener(type: string, listener: (e: Evt) => void): void;
  setAttribute(name: string, value: string): void;
  appendChild(child: Elem): unknown;
  replaceChildren(...children: Elem[]): void;
  querySelector(selector: string): Elem | null;
  querySelectorAll(selector: string): ArrayLike<Elem>;
  focus(): void;
}

export interface Doc {
  createElement(tag: string): Elem;
  querySelector(selector: string): Elem | null;
  querySelectorAll(selector: string): ArrayLike<Elem>;
  addEventListener(type: string, listener: (e: Evt) => void): void;
}

export interface Reply {
  ok: boolean;
  json(): Promise<unknown>;
}

// What `boot` reads of the page's global object; each part is absent in a
// browser that lacks it, and the feature that needs it is then left off.
export interface Globals {
  document?: Doc;
  fetch?: (url: string) => Promise<Reply>;
  navigator?: { clipboard?: { writeText(text: string): Promise<void> } };
  setTimeout?: (fn: () => void, ms: number) => unknown;
  location?: { hash: string; pathname: string; search: string; assign(url: string): void };
  history?: { replaceState(state: unknown, title: string, url: string): void };
  // Reading it can throw in a browser that blocks site data.
  localStorage?: { getItem(key: string): string | null; setItem(key: string, value: string): void };
}
