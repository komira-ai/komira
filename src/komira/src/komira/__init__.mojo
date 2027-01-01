"""komira: polars-shaped frames over your files, through the komira engine's
shared library.

    from komira import col, scan_parquet

    def main() raises:
        var trips = scan_parquet("trips.parquet")
        print(trips.group_by("city").agg(col("fare").sum().alias("total")).sort("city").collect())

`scan_parquet`, `scan_csv` and `scan_ndjson` start a `LazyFrame`, whose verbs
(`filter`, `select`, `with_columns`, `group_by(...).agg(...)`, `sort`, `head`,
`unique`, `drop_nulls`, and `join` and `join_where` with another frame) take
`Expr`s built with `col`, `lit` and `len`, with
polars' string functions under `.str` and temporal ones under `.dt`, and
`from_epoch` for counts since 1970-01-01;
`collect` runs it as a logical plan (Ctrl-C cancels it, and a `Progress`
given as `collect(progress=...)` reads its plan segments),
`collect_background` starts it and returns an `InProcessQuery` whose
`progress()`, `cancel()` and `fetch_blocking()` the program calls while it
runs, and
`sink_parquet`, `sink_csv` and `sink_ndjson` write its rows to a file;
`concat` puts the rows of several frames one after another.
`when(...).then(...).otherwise(...)` picks a value by conditions, and
`Expr.over` and `Expr.rank` compute windows. `collect` answers a `Result`;
`files` names a location as the readers and sinks make it absolute, and with a
`Credential` (`aws_keys`, `aws_profile`, `gcp_token`, `azure_key`,
`azure_sas`, `ambient`, `anonymous`) a Parquet source in an object store that `scan_parquet` reads. Every
call raises komira_error's
`KomiraError`. `len` is polars' name, so `from komira import len` hides the
builtin; `import komira` and `komira.len()` keep both. The engine is libkomira, opened from the loader's search path;
this package compiles no engine code.
"""

from .credentials import (
    Credential,
    ambient,
    anonymous,
    aws_keys,
    aws_profile,
    azure_key,
    azure_sas,
    gcp_token,
)
from .expr import (
    Expr,
    _len as len,
    col,
    from_epoch,
    lit,
    when,
)
from .files import Files, files
from .frame import (
    LazyFrame,
    LazyGroupBy,
    concat,
    scan_csv,
    scan_ndjson,
    scan_parquet,
)
from .progress import Progress
from .query import InProcessQuery, QueryProgress
from .result import Result
