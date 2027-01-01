"""komira: frames over local and object-store files, with libkomira, the komira query engine, in process.

This is an early release. The pandas-shaped `DataFrame` reads Parquet, CSV,
JSON (one object per line, or one array of records), Arrow IPC and ORC files
(`read_parquet`, `read_csv`, `read_json`, `read_feather`, `read_orc`), reads
the Parquet objects of `s3://`, `gs://` or Azure through a `files` source and
a named credential (`AwsKeys`, `AzureKey`, `AzureSas`, ...), reads a SQLite
file by `sqlite:` connection string and a Postgres table or query by
`postgresql:` connection string (`read_sql`, `read_sql_query`,
`read_sql_table`; the password is sealed as a session credential and never
enters the plan), groups and reduces them (`groupby`, `agg`), stacks frames
(`concat`), melts wide columns into long rows (`melt`), reads integers and
text as timestamps (`to_datetime`), adds the column of a Python function
declared with `@udf` (`Series.map`, `Series.apply`, run in worker processes),
and builds a plan that runs on a `Session` at `materialize()`, whose `Result` reads as
Arrow (pyarrow) (docs/design/dataframe_surface.md). `komira.pl` is the
polars-shaped form of the same frames. The package takes no SQL text: SQL runs
in the SQL shell, `komira-sql` (src/sql_shell). The public names
are exactly `__all__`; every other module is private
(docs/design/python_package.md). Importing the package does not load the
library: the first `Session()`, reader or `abi_version()` does. A name the
package does not define raises `AttributeError`, with a replacement when the
name is a pandas one komira refuses (komira/_refusals.py).

The package logs to the standard `logging` logger "komira": at DEBUG the
library it loaded and each plan's segments, at INFO a plan stopped by an
exception (a Ctrl-C's `KeyboardInterrupt`). It writes no plan or data. The
logger has a `NullHandler`, so nothing is printed unless the application
configures logging.
"""

import logging as _logging
from importlib import metadata as _metadata

from . import _credentials, _native
from ._capture import udf
from ._credentials import AwsKeys, AwsProfile, AzureKey, AzureSas, GcpServiceAccount, GcpToken
from ._cut import cut
from ._db import read_sql, read_sql_query, read_sql_table
from ._errors import (
    CredentialsError,
    DatabaseError,
    KomiraError,
    LibraryLoadError,
    MemoryLimitError,
    StorageError,
    UnsupportedCpuError,
    UnsupportedOperation,
)
from ._frame import DataFrame, concat, melt, pivot_table, read_csv, read_feather, read_json, read_parquet
from ._groupby import GroupBy
from ._orc import read_orc
from ._pivot import crosstab
from ._refusals import MODULE as _MODULE_REFUSALS
from ._refusals import refused as _refused
from ._series import Series
from ._series_dates import to_datetime
from ._session import Result, Session
from ._sources import files

_logging.getLogger("komira").addHandler(_logging.NullHandler())

#: The built-in credential of whatever identity runs the plan: locally, the
#: process's own, through the AWS and Google provider chains when a source
#: naming it is first read.
AMBIENT = _credentials.AMBIENT

#: The built-in credential of no identity: requests are not signed.
ANONYMOUS = _credentials.ANONYMOUS

try:
    #: The version of the installed distribution, `0.1.<N>` for a release.
    __version__: str = _metadata.version("komira")
except _metadata.PackageNotFoundError:
    # Run from a source tree, with no installed distribution.
    __version__ = "0.0.0"


def abi_version() -> int:
    """The C ABI version of the loaded libkomira, major * 1000 + minor (2001
    is 2.1). Loads the library if no call has yet; raises `LibraryLoadError`
    when it cannot."""
    return _native.load().abi_version


def __getattr__(name: str) -> object:
    message = None if name.startswith("_") else _refused(_MODULE_REFUSALS, name)
    if message is None:
        message = f"module 'komira' has no attribute '{name}'"
    raise AttributeError(message, name=name)


__all__ = [
    "AMBIENT",
    "ANONYMOUS",
    "AwsKeys",
    "AwsProfile",
    "AzureKey",
    "AzureSas",
    "CredentialsError",
    "DataFrame",
    "DatabaseError",
    "GcpServiceAccount",
    "GcpToken",
    "GroupBy",
    "KomiraError",
    "LibraryLoadError",
    "MemoryLimitError",
    "Result",
    "Series",
    "Session",
    "StorageError",
    "UnsupportedCpuError",
    "UnsupportedOperation",
    "__version__",
    "abi_version",
    "concat",
    "crosstab",
    "cut",
    "files",
    "melt",
    "pivot_table",
    "read_csv",
    "read_feather",
    "read_json",
    "read_orc",
    "read_parquet",
    "read_sql",
    "read_sql_query",
    "read_sql_table",
    "to_datetime",
    "udf",
]
