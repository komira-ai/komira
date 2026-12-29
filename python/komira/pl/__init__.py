"""komira.pl: the polars-shaped DataFrame surface.

    import komira.pl as kpl

    lf = kpl.scan_parquet("trips.parquet")
    out = (
        lf.filter(kpl.col("fare") > 10)
        .with_columns((kpl.col("fare") / kpl.col("miles")).alias("per_mile"))
        .sort("per_mile", descending=True)
        .head(5)
        .collect()
    )
    out.to_polars()

Lazy frames and unbound expressions, as in polars (docs/design/dataframe_surface.md).
`read_database` and `read_database_uri` read a SQLite file by `sqlite:`
connection string, or a Postgres database by `postgresql:` string, into a LazyFrame (docs/design/database_source.md): the one
pair of polars' eager `read_*` names served here, lazily, since polars has no
lazy database reader.
A frame is a plan of the package's private node tree. No verb runs a query:
the two terminals do. `collect()` encodes the plan and runs it through
libkomira's plan entry (`komira_plan_stream_run` under a run handle, or
`komira_plan_stream` on a library older than ABI 1.12), and returns the
package's `Result`, read once; `sink_csv`, `sink_parquet` and `sink_ndjson` run it there
with a write target and write the rows to a local file, returning None. Nothing
here writes SQL text, and nothing imports polars to compute.

`from_epoch` makes a Datetime or a Date of an integer column of epoch counts.

The names are exactly `__all__`. A name the module or one of its classes does
not define raises `AttributeError`; for the names in the refusal tables
(docs/design/dataframe_surface_verbs.md) the message says why the name is
missing and what to write instead.

Running a frame needs the generated plan modules (`komira.plan.v1`) and
protobuf, which the encoder imports when the first frame is made.
"""

from __future__ import annotations

from . import _names
from ._database import read_database, read_database_uri
from ._dt import ExprDateTimeNameSpace, from_epoch
from ._expr import Expr, ExprStringNameSpace, col, concat_str, len, lit, when
from ._frame import LazyFrame, concat, scan_csv, scan_ipc, scan_ndjson, scan_parquet
from ._sink import PartitionBy
from ._struct import ExprStructNameSpace

__all__ = [
    "Expr",
    "ExprDateTimeNameSpace",
    "ExprStringNameSpace",
    "ExprStructNameSpace",
    "LazyFrame",
    "PartitionBy",
    "col",
    "concat",
    "concat_str",
    "from_epoch",
    "len",
    "lit",
    "read_database",
    "read_database_uri",
    "scan_csv",
    "scan_ipc",
    "scan_ndjson",
    "scan_parquet",
    "when",
]


def __getattr__(name: str):
    raise _names.module_missing(name)


def __dir__() -> list[str]:
    return sorted(__all__)
