/** The command of the API reference's build: forwards to `main` of reference.mts (README.md). */

import { main } from "./reference.mts";

process.exitCode = await main(process.argv.slice(2), process.stderr);
