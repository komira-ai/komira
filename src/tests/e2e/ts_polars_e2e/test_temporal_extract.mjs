// The ts_polars cell temporal_extract of the surface capability matrix: each program of
// node/tests/frame_programs.ts that proves it answers as DuckDB does:
// truncation to a day, a week and a month, epoch counts, and the whole and
// fractional seconds and days of a difference of two times or two dates.

import { equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("temporal_extract");
