// The ts_polars cell write_jsonl of the surface capability matrix: each program of
// node/tests/frame_programs.ts that proves it answers as DuckDB does: the
// file sinkNdJson writes, read back with scanNdjson, holds the frame's rows.

import { equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("write_jsonl");
