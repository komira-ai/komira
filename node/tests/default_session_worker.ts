// The worker of default_session.test.ts: it plants the host it is given, makes
// two collects on its default session, and posts the addon's session counts.

import { parentPort, workerData } from "node:worker_threads";

import type { Host } from "../src/cpu.ts";
import { scanParquet } from "../src/index.ts";
import { load, setHost } from "../src/native.ts";

const { host, parquet } = workerData as { host: Host; parquet: string };
setHost(host);
await (await scanParquet(parquet).collect()).toArrow();
await (await scanParquet(parquet).collect()).toArrow();
parentPort?.postMessage(load().addon.sessionStats());
