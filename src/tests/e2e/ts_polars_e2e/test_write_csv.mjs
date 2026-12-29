// The ts_polars cell write_csv of the surface capability matrix: each program of
// node/tests/frame_programs.ts that proves it answers as DuckDB does: the file
// sinkCSV writes, read back with scanCsv, holds the frame's rows.

import { equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("write_csv");
