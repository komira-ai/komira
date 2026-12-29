// The ts_polars cell write_parquet of the surface capability matrix: each program of
// node/tests/frame_programs.ts that proves it answers as DuckDB does: the
// file sinkParquet writes, with its default codec and with snappy, read back
// with scanParquet, holds the frame's rows.

import { equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("write_parquet");
