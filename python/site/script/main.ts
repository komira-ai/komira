// site.js: starts the page's features on the browser's globals.

import { boot } from './boot.ts';
import type { Globals } from './dom.ts';

boot(globalThis as unknown as Globals);
