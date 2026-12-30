"""The write terminals' shared steps: a plan written to a file through the plan
door (docs/design/credentials_and_writes.md, section 10).

`write` wraps a plan in a `Write` root, encodes it and runs it on a session;
`destination`, `text_codec`, `parquet_codec` and `partition_columns` check a
terminal's arguments and name the path, the codec and the partition columns
the engine is given, before the library is called, and `unsupported` is the
refusal of an argument komira writes otherwise. The pandas-shaped frame's
terminals (komira/_frame.py) use them with pandas' own parameter names; the
polars-shaped frame's sinks (komira/pl/_frame.py) use `write`, `destination`,
`partition_columns` and `unsupported`, with polars' names checked in
komira/pl/_sink.py.

`write_table` is the same for a table of a SQLite file, and returns the rows
written (the verb is `to_sql`, komira/_db.py); `write_server_table` is the same
for a table of a Postgres server, whose plan names the login by the name it is
sealed under and holds no user or password.

The engine writes a file all or nothing, and refuses a destination that is a
URL (`STORAGE_URL_REFUSED`) or a codec the format does not take by name. A
partitioned write writes each file of its directory whole, but not the
directory as one unit: a failure part way leaves the files written so far.
"""

from __future__ import annotations

import os
from collections.abc import Mapping

from . import _ops
from ._errors import UnsupportedOperation
from ._session import Session, _local_path

__all__ = [
    "ALWAYS_HEADER",
    "COMMA",
    "destination",
    "parquet_codec",
    "partition_columns",
    "text_codec",
    "unsupported",
    "write",
    "write_server_table",
    "write_table",
]

# What komira's CSV writer does where pandas and polars take an option: the
# defaults of DuckDB's COPY, the only form the writer has.
COMMA = "komira writes ',' between cells"
ALWAYS_HEADER = "komira always writes the header line"

# Each suffix the `compression="infer"` of pandas reads, as the name of the
# compression it means; the longer suffixes of an archive come first.
_INFERRED = (
    (".tar.gz", "tar"),
    (".tar.xz", "tar"),
    (".tar.bz2", "tar"),
    (".tar", "tar"),
    (".gz", "gzip"),
    (".zst", "zstd"),
    (".bz2", "bz2"),
    (".zip", "zip"),
    (".xz", "xz"),
)
_TEXT_NAMES = ("gzip", "zstd")
_REFUSED_NAMES = ("bz2", "zip", "xz", "tar")
_PARQUET_NAMES = ("snappy", "gzip", "zstd", "lz4")


def write(
    session: Session,
    plan: _ops.Plan,
    sources: Mapping[str, object],
    path: str,
    fmt: str,
    codec: str | None,
    partition_by: tuple[str, ...] = (),
) -> None:
    """Runs `plan` (reading `sources`) on `session` and writes its rows to
    `path` as `fmt`, one of `_ops.WRITE_FORMATS`, compressed with `codec`
    (None for the format's default); with `partition_by`, columns of `plan`
    (`partition_columns`), as a Hive-partitioned directory. Returns once the
    write is complete; a refusal of the engine raises its error."""
    from . import _plan

    root = _ops.Write(plan, _ops.WriteTarget(path, fmt, codec, partition_by))
    session._plan_write(_plan.encode_plan(root, sources).SerializeToString())


def write_table(
    session: Session,
    plan: _ops.Plan,
    sources: Mapping[str, object],
    path: str,
    table: str,
    mode: str,
) -> int:
    """Runs `plan` (reading `sources`) on `session` and writes its rows to the
    table `table` of the SQLite file at the absolute `path`, in one of
    `_ops.DATABASE_WRITE_MODES`. Returns the number of rows written, which the
    engine answers once the write is committed; a refusal of the engine raises
    its error and leaves the table as it was."""
    from . import _plan

    root = _ops.Write(plan, _ops.DatabaseTable(path, table, mode))
    return session._plan_write(_plan.encode_plan(root, sources).SerializeToString())


def write_server_table(
    session: Session,
    plan: _ops.Plan,
    sources: Mapping[str, object],
    conn: object,
    schema: str,
    table: str,
    mode: str,
) -> int:
    """Runs `plan` (reading `sources`) on `session` and writes its rows to the
    table `schema`.`table` of the Postgres database `conn` names (a
    `komira._db.PostgresConnection`, whose login is already sealed on the
    session), in one of `_ops.DATABASE_WRITE_MODES`. The plan holds the host,
    port, database, TLS mode and the name of the login, never the user or the
    password. Returns the number of rows written, which the engine answers once
    the write is committed; a refusal of the engine raises its error and
    leaves the table as it was."""
    from . import _plan

    target = _ops.DatabaseTable(
        "",
        table,
        mode,
        host=conn.host,
        port=conn.port,
        database=conn.database,
        tls=conn.tls,
        schema=schema,
        credential=conn.credential_name(),
    )
    root = _ops.Write(plan, target)
    return session._plan_write(_plan.encode_plan(root, sources).SerializeToString())


def unsupported(verb: str, name: str, value: object, what: str) -> UnsupportedOperation:
    """The refusal of `verb`'s argument `name` at `value`, which komira does
    not write: `what` says what komira writes instead. The caller raises it."""
    return UnsupportedOperation(f"{verb}({name}={value!r}) is not supported: {what}")


def partition_columns(verb: str, name: str, value: object, columns: tuple[str, ...]) -> tuple[str, ...]:
    """The partition columns of `verb`'s argument `name` over a frame of
    `columns`: None is none (one file), a str is one column, and a list or
    tuple of str are those columns, one directory level each, in order. A
    value of another type is a `TypeError`; an empty list and a name given
    twice a `ValueError`; a name the frame lacks the frames' `KeyError`; and
    every column of the frame named is refused, since each file holds the
    columns that are not partition columns."""
    if value is None:
        return ()
    if isinstance(value, str):
        names = (value,)
    elif isinstance(value, (list, tuple)):
        names = tuple(value)
    else:
        raise TypeError(f"{verb} {name} must be a str or a list of str, not {type(value).__name__}")
    for item in names:
        if not isinstance(item, str):
            raise TypeError(f"{verb} {name} must hold str, not {type(item).__name__}")
    if not names:
        raise ValueError(f"{verb}({name}={value!r}) names no column: pass None to write one file")
    for i, item in enumerate(names):
        if item in names[:i]:
            raise ValueError(f"{verb}({name}={value!r}) names the column '{item}' twice")
    _ops.require_columns(names, columns)
    if len(names) >= len(columns):
        raise unsupported(
            verb,
            name,
            value,
            "komira writes at least one column into each file: leave a column out of the partition",
        )
    return names


def destination(path: object, verb: str) -> str:
    """The path a `verb` writes to. `None` is refused, since pandas returns the
    file's contents for it. A `str` with `://` is returned as it is, for the
    engine to refuse by name; any other path has `~` expanded and is made
    absolute against the working directory now."""
    if path is None:
        raise UnsupportedOperation(
            f"{verb}(None) returns the file's contents instead of writing it, which komira does not: "
            "pass a file path"
        )
    if isinstance(path, os.PathLike):
        path = os.fspath(path)
    if isinstance(path, str) and "://" in path:
        return path
    return _local_path(path)


def _refused_text(verb: str, name: str, inferred_from: str | None) -> UnsupportedOperation:
    if inferred_from is None:
        return UnsupportedOperation(
            f"{verb}(compression={name!r}) writes a {name} file, which komira does not write: "
            "use compression='gzip', 'zstd' or None"
        )
    return UnsupportedOperation(
        f"{verb}(compression='infer') reads {name!r} from the extension of {inferred_from!r}, "
        f"and komira does not write a {name} file: pass compression='gzip', 'zstd' or None"
    )


def text_codec(compression: object, dest: str, verb: str) -> str:
    """The codec of a CSV or JSON file a `verb` writes to `dest`, for pandas'
    `compression`: "infer" reads `dest`'s extension (`.gz` gzip, `.zst` zstd,
    else none), None is none, "gzip" and "zstd" are themselves. Other
    compressions pandas writes are refused by name, as is a dict."""
    if compression is None:
        return "uncompressed"
    if isinstance(compression, str):
        if compression in _TEXT_NAMES:
            return compression
        if compression in _REFUSED_NAMES:
            raise _refused_text(verb, compression, None)
        if compression == "infer":
            lowered = dest.lower()
            for suffix, name in _INFERRED:
                if lowered.endswith(suffix):
                    if name in _TEXT_NAMES:
                        return name
                    raise _refused_text(verb, name, dest)
            return "uncompressed"
        raise UnsupportedOperation(
            f"{verb}(compression={compression!r}) is not a compression komira writes: "
            "use 'infer', 'gzip', 'zstd' or None"
        )
    if isinstance(compression, Mapping):
        raise UnsupportedOperation(
            f"{verb}(compression={{...}}) takes the compression's options, and komira takes only its name: "
            "pass compression='gzip', 'zstd' or None"
        )
    raise TypeError(f"{verb} compression must be a str or None, not {type(compression).__name__}")


def parquet_codec(compression: object) -> str:
    """The codec of a Parquet file for `to_parquet`'s `compression`: "snappy",
    "gzip", "zstd" and "lz4" are themselves, None is none; any other is refused."""
    if compression is None:
        return "uncompressed"
    if isinstance(compression, str):
        if compression in _PARQUET_NAMES:
            return compression
        raise UnsupportedOperation(
            f"to_parquet(compression={compression!r}) is not a codec komira writes: "
            "use 'snappy', 'gzip', 'zstd', 'lz4' or None"
        )
    raise TypeError(f"to_parquet compression must be a str or None, not {type(compression).__name__}")
