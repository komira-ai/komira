// The ts_polars cell scan_parquet of the surface capability matrix: each program of
// node/tests/frame_programs.ts that proves it answers as DuckDB does.

import { equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("scan_parquet");
