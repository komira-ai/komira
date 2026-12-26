// The ts_polars cell window of the surface capability matrix: each program of
// node/tests/frame_programs.ts that proves it answers as DuckDB does: aggregates
// broadcast over the frame and over partitions, ranks, running, rolling,
// shifting and filling windows, and a filter by a window.

import { equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("window");
