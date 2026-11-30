// Stand-ins for the DOM the tests give the site script: elements that answer
// the selectors they are told they match, keep their listeners and children,
// and fire events on demand. Test support, not shipped.

import type { Doc, Elem, Evt } from './dom.ts';

type Listener = (e: Evt) => void;

export function evt(key?: string, mods: { ctrlKey?: boolean; metaKey?: boolean } = {}): Evt & { prevented: number } {
  const e = {
    prevented: 0,
    preventDefault(): void {
      e.prevented += 1;
    },
  } as Evt & { prevented: number };
  if (key !== undefined) e.key = key;
  if (mods.ctrlKey !== undefined) e.ctrlKey = mods.ctrlKey;
  if (mods.metaKey !== undefined) e.metaKey = mods.metaKey;
  return e;
}

export class FakeElem implements Elem {
  hidden = false;
  value = '';
  textContent: string | null = null;
  href = '';
  dataset: Record<string, string | undefined> = {};
  parentElement: FakeElem | null = null;
  children: FakeElem[] = [];
  attributes: Record<string, string> = {};
  focused = 0;
  listeners = new Map<string, Listener[]>();
  selectors: string[];
  tag: string;

  constructor(selectors: string[] = [], tag = 'div') {
    this.selectors = selectors;
    this.tag = tag;
  }

  addEventListener(type: string, listener: Listener): void {
    this.listeners.set(type, [...(this.listeners.get(type) ?? []), listener]);
  }

  fire(type: string, e: Evt = evt()): void {
    for (const l of this.listeners.get(type) ?? []) l(e);
  }

  setAttribute(name: string, value: string): void {
    this.attributes[name] = value;
  }

  appendChild(child: Elem): void {
    const c = child as FakeElem;
    c.parentElement = this;
    this.children.push(c);
  }

  replaceChildren(...children: Elem[]): void {
    this.children = [];
    for (const c of children) this.appendChild(c);
  }

  querySelectorAll(selector: string): FakeElem[] {
    const found: FakeElem[] = [];
    for (const c of this.children) {
      if (c.selectors.includes(selector) || c.tag === selector) found.push(c);
      found.push(...c.querySelectorAll(selector));
    }
    return found;
  }

  querySelector(selector: string): FakeElem | null {
    return this.querySelectorAll(selector)[0] ?? null;
  }

  focus(): void {
    this.focused += 1;
  }
}

export class FakeDoc implements Doc {
  root = new FakeElem();

  createElement(tag: string): FakeElem {
    return new FakeElem([], tag);
  }

  querySelector(selector: string): FakeElem | null {
    return this.root.querySelector(selector);
  }

  querySelectorAll(selector: string): FakeElem[] {
    return this.root.querySelectorAll(selector);
  }

  addEventListener(type: string, listener: Listener): void {
    this.root.addEventListener(type, listener);
  }

  fire(type: string, e: Evt = evt()): void {
    this.root.fire(type, e);
  }

  add(el: FakeElem, parent: FakeElem = this.root): FakeElem {
    parent.appendChild(el);
    return el;
  }
}

/** Lets every promise already settled run its continuations. */
export function settle(): Promise<void> {
  return new Promise((resolve) => setImmediate(resolve));
}
