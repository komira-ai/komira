"""komira: polars-shaped frames and SQL over your files, through the komira
engine's shared library.

    from komira import col, scan_parquet

    def main() raises:
        var trips = scan_parquet("trips.parquet")
        print(trips.group_by("city").agg(col("fare").sum().alias("total")).sort("city").collect())

`scan_parquet` starts a `LazyFrame`, whose verbs (`filter`, `select`,
`with_columns`, `group_by(...).agg(...)`, `sort`, `head`) take `Expr`s built
with `col`, `lit` and `len`; `collect` runs it as a logical plan. Beside it,
`Session` is one engine for SQL (`add_sql_binding` with a `files` source, then
`sql`). Both answer a `Result`. Every call raises komira_error's
`KomiraError`. `len` is polars' name, so `from komira import len` hides the
builtin; `import komira` and `komira.len()` keep both. The engine is libkomira, opened from the loader's search path;
this package compiles no engine code.
"""

from .expr import Expr, _len as len, col, lit
from .files import Files, files
from .frame import LazyFrame, LazyGroupBy, scan_parquet
from .result import Result
from .session import Session
