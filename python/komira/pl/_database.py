"""`read_database` and `read_database_uri`, polars' two database readers, over a
SQLite file, a Postgres database or a MySQL database (docs/design/database_source.md, "The
polars-shaped skin").

Both return a `LazyFrame`. polars' readers are eager, and komira.pl refuses
polars' eager `read_*` names in favour of the lazy `scan_*` ones; polars has no
lazy database reader to point at, so these two names are served, lazily, as
the one exception (decision 12 of the design). Nothing is read until the
frame runs.

The read is komira's own, through libkomira: komira/_db.py parses the
connection string into the path of the file (`sqlite:///<path>`,
`sqlite:////<absolute path>` or polars' `sqlite://<path>`), the plan carries a
`komira.sqlite.query` binding of that path and the query's text, sent to
SQLite as written, and the frame's columns are learned by the zero-row probe
the pandas-shaped readers run. A `postgres://`, `postgresql://` or
`postgresql+<driver>://` string is read as `komira.read_sql_query` reads it:
the string is parsed into host, port, database, TLS mode and login, the login
is sealed in the session as a password credential before the probe, and the
plan carries a `komira.postgres.query` binding and the credential's name, never
the string. `partition_on` with `partition_num`, and `partition_range` when
given, splits the read into ranges of an integer column: the binding carries
them as typed params. On SQLite the engine reads the ranges in order inside
one read transaction; on Postgres it reads them on several connections that
share one exported snapshot, so on either the frame's rows are exactly the
rows of one read. `schema_overrides` casts the named columns after the
read. Every other argument polars has is refused by name unless it is left at
its default.
"""

from __future__ import annotations

from collections.abc import Mapping

from komira import _db
from komira._errors import UnsupportedOperation
from komira._ops import require_columns
from komira._session import Session

from ._expr import col
from ._frame import LazyFrame, _encoder, _scan_frame, _session_of

__all__ = ["read_database", "read_database_uri"]

_INT64_MIN = -(1 << 63)
_INT64_MAX = (1 << 63) - 1

# polars' default `infer_schema_length` (its `N_INFER_DEFAULT`).
_N_INFER_DEFAULT = 100

_BATCHES = (
    "reads the result in batches, which komira does not do here: run the frame with "
    ".collect().to_reader(), which hands out batches"
)
_REASONS = {
    "iter_batches": _BATCHES,
    "batch_size": _BATCHES,
    "infer_schema_length": "is not read: komira takes each column's type from the database and infers none; "
    "leave infer_schema_length out",
    "execute_options": "is not read: komira sends the query to the database as written; write the values "
    "into the query text",
    "protocol": "is not read: komira reads through its own driver, which speaks each database's own protocol; "
    "leave protocol out",
    "engine": "is not read: komira reads through its own driver, not connectorx or ADBC; leave engine out",
    "pre_execution_query": "is not read: komira runs the one query in a read-only transaction and nothing "
    "before it; leave pre_execution_query out",
}


def _refused(reader: str, name: str, value: object) -> UnsupportedOperation:
    return UnsupportedOperation(f"{reader}({name}={value!r}) {_REASONS[name]}")


def _need_int(value: object, what: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise TypeError(f"{what} must be an int, not {type(value).__name__}")
    return value


def _partition(
    reader: str, partition_on: object, partition_range: object, partition_num: object
) -> _db.Partition | None:
    """The partition polars' three arguments ask for, checked before the
    database is touched; None without `partition_on`."""
    if partition_on is None:
        for name, value in (("partition_range", partition_range), ("partition_num", partition_num)):
            if value is not None:
                raise ValueError(
                    f"{reader}({name}={value!r}) is read only with partition_on: name the integer column to "
                    "split the read on"
                )
        return None
    column = _db._need_str(partition_on, "partition_on")
    if column == "":
        raise ValueError(f"{reader}(partition_on='') names no column")
    if partition_num is None:
        raise ValueError(f"{reader}(partition_on={column!r}) needs partition_num, the number of ranges to read")
    num = _need_int(partition_num, "partition_num")
    if not 1 <= num <= _INT64_MAX:
        raise ValueError(f"{reader}(partition_num={num}) must be from 1 to {_INT64_MAX}")
    if partition_range is None:
        return _db.Partition(column, num)
    if not isinstance(partition_range, (tuple, list)):
        raise TypeError(f"partition_range must be a tuple of two ints, not {type(partition_range).__name__}")
    if len(partition_range) != 2:
        raise ValueError(
            f"{reader}(partition_range={partition_range!r}) must hold two ints, the lowest and highest values "
            "of the range"
        )
    lo, hi = (_need_int(v, "a value of partition_range") for v in partition_range)
    if not (_INT64_MIN <= lo <= _INT64_MAX and _INT64_MIN <= hi <= _INT64_MAX):
        raise ValueError(
            f"{reader}(partition_range=({lo}, {hi})) holds a value outside the range of a 64-bit integer"
        )
    if lo > hi:
        raise ValueError(f"{reader}(partition_range=({lo}, {hi})) has its first value above its second")
    return _db.Partition(column, num, (lo, hi))


def _overrides(schema_overrides: object) -> dict:
    if schema_overrides is None:
        return {}
    if not isinstance(schema_overrides, Mapping):
        raise TypeError(
            f"schema_overrides must be a dict of column names to dtypes, not {type(schema_overrides).__name__}"
        )
    return dict(schema_overrides)


def _lazy_frame(session: Session, binding) -> LazyFrame:
    """The frame of a read whose columns the binding carries; its scan key is
    the read's identity, and holds the login's name when the binding has one."""
    key = f"{binding.name}#{binding.fingerprint:016x}"
    if binding.HasField("access"):
        key += "@" + binding.access.credential
    source = _encoder().binding_source(binding.SerializeToString())
    return _scan_frame(session, key, "database", source, binding.schema)


def _read(
    session: Session,
    connection: object,
    query: str,
    partition: _db.Partition | None,
    overrides: dict,
    reader: str,
    arg: str,
) -> LazyFrame:
    if _db.names_mysql(connection):
        mysql = _db.parse_mysql_connection(connection, reader, arg)
        if partition is not None:
            raise _partition_on_mysql(reader)
        return _read_mysql(session, mysql, query, overrides)
    if _db.names_postgres(connection):
        conn = _db.parse_postgres_connection(connection, reader, arg)
        _db._seal_login(session, conn)
        fields = _db._probe(session, _db.postgres_query_binding(conn, query, partition=partition))
        frame = _lazy_frame(session, _db.postgres_query_binding(conn, query, fields, partition=partition))
    else:
        path = _db.parse_sqlite_connection(connection, reader, arg)
        fields = _db._probe(session, _db.query_binding(path, query, partition=partition))
        frame = _lazy_frame(session, _db.query_binding(path, query, (), fields, partition))
    return _finish(frame, overrides)


def _finish(frame: LazyFrame, overrides: dict) -> LazyFrame:
    if not overrides:
        return frame
    require_columns(list(overrides), tuple(frame.columns))
    return frame.with_columns(*[col(name).cast(dtype) for name, dtype in overrides.items()])


def _read_mysql(session: Session, conn: _db.MysqlConnection, query: str, overrides: dict) -> LazyFrame:
    _db._seal_login(session, conn)
    fields = _db._probe(session, _db.mysql_query_binding(conn, query))
    return _finish(_lazy_frame(session, _db.mysql_query_binding(conn, query, fields)), overrides)


def _partition_on_mysql(reader: str) -> UnsupportedOperation:
    code = _db.PARTITION_UNSUPPORTED
    return UnsupportedOperation(
        f"{code}: {reader}(partition_on=...) is not read on MySQL, which cannot share one snapshot between "
        "connections: read the query without partition_on",
        code=code,
        step="bind",
    )


def read_database(
    query: str,
    connection: str,
    *,
    iter_batches: bool = False,
    batch_size: int | None = None,
    schema_overrides: Mapping | None = None,
    infer_schema_length: int | None = _N_INFER_DEFAULT,
    execute_options: dict | None = None,
    session: Session | None = None,
) -> LazyFrame:
    """A lazy frame of the rows of `query`, in the database's own SQL, over
    the SQLite file the connection string `connection` names: `sqlite:///<path>`
    (relative to the working directory now), `sqlite:////<absolute path>` or
    `sqlite://<path>`; or over the Postgres database a `postgres://`,
    `postgresql://` or `postgresql+<driver>://` string names, with
    `?sslmode=verify-full` (the default) or `?sslmode=require`, as
    `komira.read_sql_query` reads it; or over the MySQL database of
    `mysql://<user>:<password>@<host>[:<port>]/<database>` (also
    `mysql+<driver>://`; the password is sealed in the session, never in the
    plan; a DECIMAL column stays a decimal). Another library's connection
    object, and a string that is not a URL of one of those komira reads, are
    `UnsupportedOperation`. The text is sent as written. The columns are
    learned now, so a missing file, a text the database cannot prepare, a file
    that is not a database and a Postgres or MySQL login or TLS failure raise here; the
    rows are read when the frame runs. `schema_overrides` casts the named
    columns after the read. `iter_batches`, `batch_size`, `execute_options`
    and an `infer_schema_length` other than 100 raise `UnsupportedOperation`.
    The frame runs on `session`, the process's default session when None."""
    reader = "read_database"
    if iter_batches is not False:
        raise _refused(reader, "iter_batches", iter_batches)
    if batch_size is not None:
        raise _refused(reader, "batch_size", batch_size)
    if type(infer_schema_length) is not int or infer_schema_length != _N_INFER_DEFAULT:
        raise _refused(reader, "infer_schema_length", infer_schema_length)
    if execute_options is not None:
        raise _refused(reader, "execute_options", execute_options)
    text = _db._need_str(query, "query")
    overrides = _overrides(schema_overrides)
    return _read(_session_of(session), connection, text, None, overrides, reader, "connection")


def read_database_uri(
    query: str,
    uri: str,
    *,
    partition_on: str | None = None,
    partition_range: tuple[int, int] | None = None,
    partition_num: int | None = None,
    protocol: str | None = None,
    engine: str | None = None,
    schema_overrides: Mapping | None = None,
    execute_options: dict | None = None,
    pre_execution_query: str | list[str] | None = None,
    session: Session | None = None,
) -> LazyFrame:
    """A lazy frame of the rows of `query` over the SQLite file or Postgres
    database `uri` names, as `read_database` reads them. `partition_on` names an integer column of
    the result and `partition_num` how many ranges of it to read;
    `partition_range`, a (low, high) pair, places the cuts, and without it
    the column's minimum and maximum do. The first range also reads NULLs and
    the first and last are open-ended, so the frame's rows are exactly those
    of one read, range by range (on Postgres, read on several connections
    that share one snapshot): sort the frame for an order. On a `mysql://`
    `uri`, `partition_on` raises `UnsupportedOperation`
    (`DATABASE_PARTITION_UNSUPPORTED`) before any connection. A column that is not an integer column of the result, and a
    query that cannot be read as a subquery (on SQLite, a `;` at its end;
    on Postgres, one final `;` is left out and a text that is not one
    SELECT is refused), raise
    `UnsupportedOperation` (`DATABASE_PARTITION_UNSUPPORTED`) here. A list
    of queries, `protocol`, `engine`, `execute_options` and
    `pre_execution_query` raise `UnsupportedOperation`."""
    reader = "read_database_uri"
    for name, value in (
        ("protocol", protocol),
        ("engine", engine),
        ("execute_options", execute_options),
        ("pre_execution_query", pre_execution_query),
    ):
        if value is not None:
            raise _refused(reader, name, value)
    if isinstance(query, (list, tuple)):
        raise UnsupportedOperation(
            f"{reader}(query=<{type(query).__name__}>) is refused: komira reads one query, and partition_on "
            "splits it; read each query with its own call and stack the frames with komira.pl.concat"
        )
    text = _db._need_str(query, "query")
    partition = _partition(reader, partition_on, partition_range, partition_num)
    overrides = _overrides(schema_overrides)
    return _read(_session_of(session), uri, text, partition, overrides, reader, "uri")
