"""The readers of a database: `read_sql`, `read_sql_query` and `read_sql_table`
over a SQLite file (docs/design/database_source.md, "Python surface"), the
connection string, binding and probe that `komira.pl`'s `read_database` and
`read_database_uri` (komira/pl/_database.py) share with them, and
`DataFrame.to_sql`, which writes a frame's rows to a table of one
(docs/design/database_table_write.md).

The connection string is read here and nowhere else. `parse_sqlite_connection`
turns a `sqlite:` string into the absolute path of the file, and the plan
carries only typed fields of the read: a binding of the kind
`komira.sqlite.table` (params `path` and `table`) or `komira.sqlite.query`
(params `path`, `query` and one `arg.<i>` per value of `params`; a read split
on an integer column adds `partition_column`, `partition_num`, and
`partition_lo` and `partition_hi` when a range places the cuts). The string
as written is in no binding, no message and no log.

The columns of a read are learned by a probe: a plan that is a LIMIT 0 over a
scan of the binding with no columns, run through `Session._plan_stream`. The
engine opens the database, resolves the table or prepares the query, and
answers an empty stream whose Arrow schema is the columns; nothing is stepped.
The frame's binding then carries that schema, and its fingerprint (the same
FNV-1a fold the engine computes of the kind's name and params,
`scan_source.scan_params`) is what the engine computes for the same read.

A `postgresql:` string is read the same way: `parse_postgres_connection` turns
it into the host, port, database, user, password and TLS mode, the plan
carries a binding of the kind `komira.postgres.table` (params `host`, `port`,
`database`, `tls`, `schema` and `table`) or `komira.postgres.query` (params
`host`, `port`, `database`, `tls` and `query`; a read split on an integer
column, which only `komira.pl`'s `read_database_uri` asks for, adds
`partition_column`, `partition_num`, and `partition_lo` and `partition_hi`
when a range places the cuts) and, as `access.credential`, the name of the
login, and nothing else of the string. The reader seals the user
and password in the session as a password credential under that generated
name before the probe, so they reach the library through the credential calls
and never through a plan, a message or a log.

A `mysql:` string is read the same way (`parse_mysql_connection`): the binding
is of the kind `komira.mysql.table` (params `host`, `port`, `database`, `tls`
and `table`) or `komira.mysql.query` (the same with `query`), `tls` is always
`verify-full`, and the login is sealed under the credential name as for
Postgres. The columns of a MySQL read may be DECIMAL, which `learned_fields`
carries with its precision and scale; a MySQL TIMESTAMP is a TIMESTAMP with no
zone, as DuckDB reads it.

`to_sql` is defined here and attached to `DataFrame` at the end of the module,
since a frame module may not name SQL and `_frame` cannot import this module.
The write's plan carries a `DatabaseTable` target of typed fields (the
absolute path, the table name, the mode; for a `postgresql:` string the host,
port, database, TLS mode, schema, table, mode and `access.credential`, the name
the login is sealed under in the session before the write), never the
connection string.

The module imports no database library and no protobuf at import: the plan
modules are imported on the first reader.
"""

from __future__ import annotations

import dataclasses
import datetime
import hashlib
import os
import re
import struct
from collections.abc import Iterable, Sequence
from typing import TYPE_CHECKING, NamedTuple
from urllib.parse import unquote_to_bytes

from ._credentials import MAX_VALUE_BYTES, _PasswordCredential
from ._errors import CredentialsError, KomiraError, UnsupportedOperation
from ._frame import DataFrame, _encoder, _scan_frame, _session_of, _wire
from ._session import Session
from ._write import unsupported, write_server_table, write_table

if TYPE_CHECKING:
    from .plan.v1 import plan_pb2

__all__ = ["read_sql", "read_sql_query", "read_sql_table", "to_sql"]

TABLE_KIND_NAME = "komira.sqlite.table"
QUERY_KIND_NAME = "komira.sqlite.query"
POSTGRES_TABLE_KIND_NAME = "komira.postgres.table"
POSTGRES_QUERY_KIND_NAME = "komira.postgres.query"
MYSQL_TABLE_KIND_NAME = "komira.mysql.table"
MYSQL_QUERY_KIND_NAME = "komira.mysql.query"

CREDENTIAL_UNBOUND = "CREDENTIAL_UNBOUND"
LOCATION_REFUSED = "DATABASE_LOCATION_REFUSED"
PARTITION_UNSUPPORTED = "DATABASE_PARTITION_UNSUPPORTED"
TABLE_NOT_FOUND = "DATABASE_TABLE_NOT_FOUND"
URL_REFUSED = "STORAGE_URL_REFUSED"


def _mysql_spelling(arg: str) -> str:
    """How to write a MySQL string, for the messages of the argument `arg`."""
    return f'pass {arg}="mysql://<user>:<password>@<host>[:<port>]/<database>"'


def _pg_spelling(arg: str) -> str:
    """How to write a Postgres string, for the messages of the argument `arg`."""
    return f'pass {arg}="postgresql://<user>:<password>@<host>[:<port>]/<database>"'

_MASK = (1 << 64) - 1
_FNV64_OFFSET = 14695981039346656037
_FNV64_PRIME = 1099511628211
_FNV32_OFFSET = 2166136261
_FNV32_PRIME = 16777619

# The tag a value of each param type has in the identity fold
# (src/scan_source/scan_params.mojo), not the tag it has on the wire.
_FOLD_TAGS = {"str": 0, "i64": 1, "f64": 3, "bool": 4, "bytes": 5}

# The comparison operators of `GATE_OPS_COMPARISON`
# (src/scan_source/pushdown_gate.mojo): EQ, NE, LT, LE, GT and GE.
_COMPARISON_OPS = 63

_INT64_MIN = -(1 << 63)
_INT64_MAX = (1 << 63) - 1

# The name of each column type the engine's Arrow export can answer for a
# SQLite read, by pyarrow's name for it, and the Arrow type the scan has.
_ARROW_NAMES = {
    "binary": "binary",
    "binary_view": "binary",
    "bool": "bool",
    "date32[day]": "date32",
    "double": "float64",
    "float": "float32",
    "halffloat": "float16",
    "int16": "int16",
    "int32": "int32",
    "int64": "int64",
    "int8": "int8",
    "large_binary": "binary",
    "large_string": "string",
    "string": "string",
    "string_view": "string",
    "timestamp[ms]": "timestamp_ms",
    "timestamp[ns]": "timestamp_ns",
    "timestamp[s]": "timestamp_s",
    "timestamp[us]": "timestamp_us",
    "uint16": "uint16",
    "uint32": "uint32",
    "uint64": "uint64",
    "uint8": "uint8",
}

_URL_HEAD = re.compile(r"([A-Za-z][A-Za-z0-9+.\-]*)://(.*)", re.DOTALL)
_SERVERS = ("mysql", "postgres", "postgresql")
_POSTGRES_SCHEME = re.compile(r"postgres(?:ql)?(?:\+[a-z0-9_]+)?")
_POSTGRES_PORT = 5432
_MYSQL_SCHEME = re.compile(r"mysql(?:\+[a-z0-9_]+)?")
_MYSQL_PORT = 3306
_DECIMAL_TYPE = re.compile(r"decimal128\((\d+), (\d+)\)")
_UTC_TIMESTAMP = "timestamp[us, tz=UTC]"
_TLS_MODES = ("require", "verify-full")
# What a host or a database name never holds: a character of a connection
# string's structure, or a space or control character.
_SHAPED = re.compile(r"[@/?#=\s\x00-\x1f\x7f]")


class _NoDefault:
    """The default of `dtype_backend`, which pandas tells apart from every
    value a caller can pass."""

    def __repr__(self) -> str:
        return "<no_default>"


_NO_DEFAULT = _NoDefault()


# ---- the connection string ----------------------------------------------------------


def _refused(
    reader: str,
    arg: str,
    reason: str,
    code: str = LOCATION_REFUSED,
    cls: type[KomiraError] = UnsupportedOperation,
) -> KomiraError:
    """The refusal of a connection string, before the library is called. The
    message names the reader, its argument and the reason, never the string."""
    return cls(f"{code}: {reader}({arg}=...) {reason}", code=code, step="bind")


def _type_name(value: object) -> str:
    cls = type(value)
    return cls.__qualname__ if cls.__module__ == "builtins" else f"{cls.__module__}.{cls.__qualname__}"


_READING = ("read", "reads", "read from")
_WRITING = ("write", "writes", "written to")


def parse_sqlite_connection(con: object, reader: str, arg: str = "con", *, writing: bool = False) -> str:
    """The absolute path of the SQLite file the connection string `con` names.

    `sqlite:///<path>` is relative to the working directory now,
    `sqlite:////<path>` absolute, and `sqlite://<path>` the form polars
    documents. The scheme is `sqlite` in any case and nothing after it; the
    path is percent-decoded as UTF-8. `reader` and `arg` are the reader and
    argument the messages name (`con` for pandas' readers, `connection` and
    `uri` for polars').

    Another library's connection object is `UnsupportedOperation`; a string
    that is not a SQLite URL komira reads is `UnsupportedOperation` with the
    code `DATABASE_LOCATION_REFUSED` (a path holding `://`:
    `STORAGE_URL_REFUSED`), step "bind". No message holds the string. With
    `writing` the messages say write where they say read."""
    verb, verbs, verbed = _WRITING if writing else _READING
    spelling = f'pass {arg}="sqlite:///<path>"'
    if not isinstance(con, str):
        raise UnsupportedOperation(
            f"{reader}({arg}=<{_type_name(con)}>) {verbs} through komira's own driver: {spelling}"
        )
    head = _URL_HEAD.fullmatch(con)
    if head is None:
        raise _refused(reader, arg, f"is not a URL: {spelling}")
    scheme = head.group(1).lower()
    if scheme.startswith("sqlite+"):
        raise _refused(
            reader, arg, f"names a driver after sqlite: komira {verbs} through its own driver, so {spelling}"
        )
    if scheme != "sqlite":
        base = scheme.split("+", 1)[0]
        if base in _SERVERS:
            raise _refused(reader, arg, f"is a {base} URL, which komira does not {verb} yet: {spelling}")
        raise _refused(reader, arg, f"is a {scheme} URL, which komira does not {verb}: {spelling}")
    rest, hash_, _ = head.group(2).partition("#")
    rest, question, query = rest.partition("?")
    if question:
        name = query.split("&", 1)[0].partition("=")[0]
        if name == "":
            raise _refused(reader, arg, f"has a query string, which komira does not {verb} on sqlite: remove it")
        name = _decode(name, reader, arg)
        raise _refused(
            reader, arg, f"has the query parameter '{name}', which komira does not {verb} on sqlite: remove it"
        )
    if hash_:
        raise _refused(reader, arg, "has a fragment: remove it, and write a '#' in the path as %23")
    path = _decode(rest[1:] if rest.startswith("/") else rest, reader, arg)
    if path == "" or path == ":memory:":
        raise _refused(
            reader,
            arg,
            f"names no database file, and an in-memory database has none komira can open: {spelling}",
        )
    if "\0" in path:
        raise _refused(reader, arg, "has a path that holds a NUL character")
    if path.startswith("file:"):
        raise _refused(reader, arg, f"has a path that starts with 'file:', a SQLite URI, which komira does not {verb}")
    if "://" in path:
        raise _refused(
            reader, arg, f"names a database file at a URL, and a SQLite file is {verbed} a local path", URL_REFUSED
        )
    return os.path.abspath(path)


def _decode(text: str, reader: str, arg: str) -> str:
    try:
        return unquote_to_bytes(text).decode("utf-8")
    except UnicodeDecodeError:
        raise _refused(reader, arg, "has a percent-escape that is not valid UTF-8") from None


# ---- the Postgres connection string -------------------------------------------------


@dataclasses.dataclass(frozen=True)
class PostgresConnection:
    """What a `postgresql:` connection string says, parsed. The user and the
    password are in no `repr`; the plan takes only `host`, `port`, `database`
    and `tls`, and the login goes to the library as a credential."""

    host: str
    port: int
    database: str
    user: str = dataclasses.field(repr=False)
    password: str = dataclasses.field(repr=False)
    tls: str

    def credential_name(self) -> str:
        """The name the login is sealed under: `uri.` and the first 16 hex
        digits of the SHA-256 of `postgresql://<user>@<host>:<port>/<database>`,
        so the name says nothing of the password."""
        text = f"postgresql://{self.user}@{self.host}:{self.port}/{self.database}"
        return "uri." + hashlib.sha256(text.encode("utf-8")).hexdigest()[:16]

    def location(self) -> str:
        """The location a message names: `postgres://<host>:<port>/<database>`."""
        return f"postgres://{self.host}:{self.port}/{self.database}"


def names_postgres(con: object) -> bool:
    """Whether `con` is a string of the scheme `postgres`, `postgresql` or
    `postgresql+<driver>` (in any case)."""
    if not isinstance(con, str):
        return False
    head = _URL_HEAD.fullmatch(con)
    return head is not None and _POSTGRES_SCHEME.fullmatch(head.group(1).lower()) is not None


def _split_host(hostport: str, reader: str, arg: str, spelling: str) -> tuple[str, str | None]:
    """The raw host and the raw port (None when there is none) of `hostport`;
    `spelling` is how to write the string, for the messages."""
    if hostport.startswith("["):
        host, close, tail = hostport[1:].partition("]")
        if not close or (tail and not tail.startswith(":")):
            raise _refused(
                reader, arg, f"has a host that opens a '[' and does not close it before the port: {spelling}"
            )
        return host, tail[1:] if tail else None
    host, colon, port = hostport.rpartition(":")
    if not colon:
        return hostport, None
    if ":" in host:
        raise _refused(reader, arg, "has a host with a ':' outside brackets: write an IPv6 address as [::1]")
    return host, port


def parse_postgres_connection(con: str, reader: str, arg: str = "con") -> PostgresConnection:
    """The parts of the Postgres connection string `con`: `postgres://`,
    `postgresql://` or `postgresql+<driver>://` (the driver is ignored, in any
    case of the scheme), `<user>:<password>@<host>[:<port>]/<database>` with
    the port 5432 when absent, and `?sslmode=verify-full` (the default) or
    `?sslmode=require`. User, password, host and database are
    percent-decoded as UTF-8.

    A string with no host, a bad port, a Unix-domain socket host, a host or
    database holding `@`, `/`, `?`, `#`, `=` or a space, no database, a path
    of more than one segment, a fragment, a query parameter other than
    `sslmode`, an `sslmode` of another value, no user, or a user or password
    that is too long or holds a NUL is `UnsupportedOperation`
    (`DATABASE_LOCATION_REFUSED`, step "bind"); no password is
    `CredentialsError` (`CREDENTIAL_UNBOUND`, step "bind"). No message holds
    the string, a user or a password. `arg` is the name of the argument the
    messages give for the string (`con` for pandas' readers, `connection` and
    `uri` for polars')."""
    spelling = _pg_spelling(arg)
    head = _URL_HEAD.fullmatch(con)
    if head is None or _POSTGRES_SCHEME.fullmatch(head.group(1).lower()) is None:
        raise _refused(reader, arg, f"is not a Postgres URL: {spelling}")
    rest, hash_, _ = head.group(2).partition("#")
    if hash_:
        raise _refused(reader, arg, "has a fragment: remove it, and write a '#' in the password as %23")
    rest, question, query = rest.partition("?")
    authority, slash, path = rest.partition("/")
    userinfo, at, hostport = authority.rpartition("@")
    raw_host, raw_port = _split_host(hostport, reader, arg, spelling)
    host = _decode(raw_host, reader, arg)
    if host == "":
        raise _refused(reader, arg, f"has no host: {spelling}")
    if host.startswith("/"):
        raise _refused(
            reader, arg, "has a Unix-domain socket as its host, which komira does not read: name a host and a port"
        )
    if _SHAPED.search(host):
        raise _refused(reader, arg, "has a host that holds one of @ / ? # = a space or a control character")
    port = _POSTGRES_PORT
    if raw_port is not None:
        if not (raw_port.isascii() and raw_port.isdigit() and 1 <= int(raw_port) <= 65535):
            raise _refused(reader, arg, "has a port that is not a number from 1 to 65535")
        port = int(raw_port)
    if "/" in path:
        raise _refused(reader, arg, "has more than one segment after the host: the database name is the only one")
    database = _decode(path, reader, arg)
    if database == "":
        raise _refused(reader, arg, f"names no database: {spelling}")
    if _SHAPED.search(database):
        raise _refused(reader, arg, "has a database name that holds one of @ / ? # = a space or a control character")
    raw_user, _, raw_password = userinfo.partition(":") if at else ("", "", "")
    user = _decode(raw_user, reader, arg)
    if user == "":
        raise _refused(reader, arg, f"has no user: {spelling}")
    tls = _sslmode(query, reader, arg) if question else "verify-full"
    password = _decode(raw_password, reader, arg)
    if password == "":
        raise _refused(
            reader,
            arg,
            "has no password, which komira reads from the URL alone (no ~/.pgpass, no environment): "
            + spelling,
            CREDENTIAL_UNBOUND,
            CredentialsError,
        )
    if "\0" in user or "\0" in password:
        raise _refused(reader, arg, "has a user or password that holds a NUL character")
    if max(len(user.encode("utf-8")), len(password.encode("utf-8"))) > MAX_VALUE_BYTES:
        raise _refused(reader, arg, f"has a user or password longer than {MAX_VALUE_BYTES} bytes of UTF-8")
    return PostgresConnection(host=host, port=port, database=database, user=user, password=password, tls=tls)


def _sslmode(query: str, reader: str, arg: str) -> str:
    """The TLS mode of the query string `query`: `sslmode` is the only option
    read, once, as `verify-full` or `require`; `verify-full` when it is not
    given. A parameter of another name is named by its position (from 1),
    never by its text, which may be a password pasted in the wrong place."""
    tls = None
    for position, pair in enumerate(query.split("&"), start=1):
        name, _, value = pair.partition("=")
        name = _decode(name, reader, arg)
        if name == "":
            raise _refused(reader, arg, "has an empty query parameter: remove it")
        if name != "sslmode":
            raise _refused(
                reader,
                arg,
                f"has a query parameter other than sslmode at position {position}, "
                "which komira does not read on postgres: remove it",
            )
        if tls is not None:
            raise _refused(reader, arg, "has sslmode more than once: write it once")
        tls = _decode(value, reader, arg)
        if tls not in _TLS_MODES:
            raise _refused(
                reader,
                arg,
                "has an sslmode other than verify-full or require, which komira does not read: "
                "write sslmode=verify-full (the default) or sslmode=require",
            )
    return tls or "verify-full"


# ---- the MySQL connection string ----------------------------------------------------


@dataclasses.dataclass(frozen=True)
class MysqlConnection:
    """What a `mysql:` connection string says, parsed. The user and the
    password are in no `repr`; the plan takes only `host`, `port`, `database`
    and `tls` (always `verify-full`), and the login goes to the library as a
    credential."""

    host: str
    port: int
    database: str
    user: str = dataclasses.field(repr=False)
    password: str = dataclasses.field(repr=False)
    tls: str = "verify-full"

    def credential_name(self) -> str:
        """The name the login is sealed under: `uri.` and the first 16 hex
        digits of the SHA-256 of `mysql://<user>@<host>:<port>/<database>`, so
        the name says nothing of the password."""
        text = f"mysql://{self.user}@{self.host}:{self.port}/{self.database}"
        return "uri." + hashlib.sha256(text.encode("utf-8")).hexdigest()[:16]

    def location(self) -> str:
        """The location a message names: `mysql://<host>:<port>/<database>`,
        an IPv6 host in brackets."""
        host = f"[{self.host}]" if ":" in self.host else self.host
        return f"mysql://{host}:{self.port}/{self.database}"


def names_mysql(con: object) -> bool:
    """Whether `con` is a string of the scheme `mysql` or `mysql+<driver>` (in
    any case)."""
    if not isinstance(con, str):
        return False
    head = _URL_HEAD.fullmatch(con)
    return head is not None and _MYSQL_SCHEME.fullmatch(head.group(1).lower()) is not None


def parse_mysql_connection(con: str, reader: str, arg: str = "con") -> MysqlConnection:
    """The parts of the MySQL connection string `con`: `mysql://` or
    `mysql+<driver>://` (the driver is ignored, in any case of the scheme),
    `<user>:<password>@<host>[:<port>]/<database>` with the port 3306 when
    absent. User, password, host and database are percent-decoded as UTF-8. The
    TLS mode is always `verify-full`. `reader` and `arg` are the reader and
    argument the messages name.

    A string with no host, a bad port, a Unix-domain socket host, a host or
    database holding `@`, `/`, `?`, `#`, `=` or a space, no database, a path
    of more than one segment, a fragment, any query parameter, no user, or a
    user or password that is too long or holds a NUL is `UnsupportedOperation`
    (`DATABASE_LOCATION_REFUSED`, step "bind"); no password is
    `CredentialsError` (`CREDENTIAL_UNBOUND`, step "bind"). No message holds
    the string, a user or a password."""
    spelling = _mysql_spelling(arg)
    head = _URL_HEAD.fullmatch(con)
    if head is None or _MYSQL_SCHEME.fullmatch(head.group(1).lower()) is None:
        raise _refused(reader, arg, f"is not a MySQL URL: {spelling}")
    rest, hash_, _ = head.group(2).partition("#")
    if hash_:
        raise _refused(reader, arg, "has a fragment: remove it, and write a '#' in the password as %23")
    rest, question, query = rest.partition("?")
    authority, _, path = rest.partition("/")
    userinfo, at, hostport = authority.rpartition("@")
    raw_host, raw_port = _split_host(hostport, reader, arg, spelling)
    host = _decode(raw_host, reader, arg)
    if host == "":
        raise _refused(reader, arg, f"has no host: {spelling}")
    if host.startswith("/"):
        raise _refused(
            reader, arg, "has a Unix-domain socket as its host, which komira does not read: name a host and a port"
        )
    if _SHAPED.search(host):
        raise _refused(reader, arg, "has a host that holds one of @ / ? # = a space or a control character")
    port = _MYSQL_PORT
    if raw_port is not None:
        if not (raw_port.isascii() and raw_port.isdigit() and 1 <= int(raw_port) <= 65535):
            raise _refused(reader, arg, "has a port that is not a number from 1 to 65535")
        port = int(raw_port)
    if "/" in path:
        raise _refused(reader, arg, "has more than one segment after the host: the database name is the only one")
    database = _decode(path, reader, arg)
    if database == "":
        raise _refused(reader, arg, f"names no database: {spelling}")
    if _SHAPED.search(database):
        raise _refused(reader, arg, "has a database name that holds one of @ / ? # = a space or a control character")
    raw_user, _, raw_password = userinfo.partition(":") if at else ("", "", "")
    user = _decode(raw_user, reader, arg)
    if user == "":
        raise _refused(reader, arg, f"has no user: {spelling}")
    if question:
        _no_query_parameter(query, reader, arg)
    password = _decode(raw_password, reader, arg)
    if password == "":
        raise _refused(
            reader,
            arg,
            "has no password, which komira reads from the URL alone (no option file, no environment): "
            + spelling,
            CREDENTIAL_UNBOUND,
            CredentialsError,
        )
    if "\0" in user or "\0" in password:
        raise _refused(reader, arg, "has a user or password that holds a NUL character")
    if max(len(user.encode("utf-8")), len(password.encode("utf-8"))) > MAX_VALUE_BYTES:
        raise _refused(reader, arg, f"has a user or password longer than {MAX_VALUE_BYTES} bytes of UTF-8")
    return MysqlConnection(host=host, port=port, database=database, user=user, password=password)


def _no_query_parameter(query: str, reader: str, arg: str) -> None:
    """Refuses the first parameter of the query string `query`, by its
    position (from 1), never by its text, which may be a password pasted in
    the wrong place."""
    for position, pair in enumerate(query.split("&"), start=1):
        if pair.partition("=")[0] == "":
            raise _refused(reader, arg, "has an empty query parameter: remove it")
        raise _refused(
            reader,
            arg,
            f"has a query parameter at position {position}, which komira does not read on mysql: remove it",
        )


# ---- the values of params -----------------------------------------------------------


def bind_args(params: object, reader: str) -> list[tuple[str, object]]:
    """The `(type, value)` of each value of `params`, in order: `str`, `i64`,
    `f64`, `bool` or `bytes` (the bytes as lower-case hex), the encoding of the
    binding's `arg.<i>` params. A date is its ISO text and a naive datetime
    the text Python's sqlite3 adapter binds. `None` is no values."""
    if params is None:
        return []
    if not isinstance(params, (list, tuple)):
        raise UnsupportedOperation(
            f"{reader}(params=<{_type_name(params)}>) is not read: pass a list or tuple of values"
            " for SQLite's ? placeholders"
        )
    return [_bind_arg(i, value, reader) for i, value in enumerate(params)]


def _bind_arg(i: int, value: object, reader: str) -> tuple[str, object]:
    here = f"{reader}(params[{i}]"
    if value is None:
        raise UnsupportedOperation(
            f"{here}=None) is refused: SQLite binds no NULL through params, so write NULL in the query text"
        )
    if isinstance(value, bool):
        return ("bool", value)
    if isinstance(value, int):
        if not _INT64_MIN <= value <= _INT64_MAX:
            raise UnsupportedOperation(
                f"{here}) is an int outside the range of a 64-bit integer, which SQLite binds: "
                "pass the value as text and cast it in the query"
            )
        return ("i64", value)
    if isinstance(value, float):
        return ("f64", value)
    if isinstance(value, str):
        return ("str", _utf8(value, f"{here})"))
    if isinstance(value, (bytes, bytearray)):
        return ("bytes", bytes(value).hex())
    if isinstance(value, datetime.datetime):
        if value.tzinfo is not None:
            raise UnsupportedOperation(
                f"{here}) is a datetime with a time zone, which SQLite has no type for: "
                "convert it to the zone you mean and pass it with tzinfo=None"
            )
        return ("str", value.isoformat(sep=" "))
    if isinstance(value, datetime.date):
        return ("str", value.isoformat())
    raise UnsupportedOperation(
        f"{here}=<{_type_name(value)}>) is not a type SQLite binds: pass an int, float, str, bool, bytes, "
        "datetime.date or naive datetime.datetime"
    )


def _utf8(value: str, what: str) -> str:
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        raise ValueError(f"{what} is not valid UTF-8") from None
    return value


# ---- the binding --------------------------------------------------------------------


def _hash_string(text: str, seed: int) -> int:
    h = seed
    for byte in text.encode("utf-8"):
        h = ((h ^ byte) * _FNV64_PRIME) & _MASK
    return h


def _combine(a: int, b: int) -> int:
    return ((a ^ b) * _FNV64_PRIME) & _MASK


def kind_id(kind_name: str) -> int:
    """The FNV-1a (32-bit) hash of a kind's name: its `kind_id`."""
    h = _FNV32_OFFSET
    for byte in kind_name.encode("utf-8"):
        h = ((h ^ byte) * _FNV32_PRIME) & 0xFFFFFFFF
    return h


def fingerprint(kind_name: str, params: dict[str, tuple[str, object]]) -> int:
    """The identity of a read: the kind's name and every param, folded in key
    order, as `ScanParams.hash_into` does."""
    h = _hash_string(kind_name, _FNV64_OFFSET)
    h = _combine(h, len(params))
    for key in sorted(params):
        kind, value = params[key]
        h = _combine(_hash_string(key, h), _FOLD_TAGS[kind])
        if kind in ("str", "bytes"):
            h = _hash_string(str(value), h)
        elif kind == "f64":
            h = _combine(h, struct.unpack("<Q", struct.pack("<d", value))[0])
        else:
            h = _combine(h, int(value) & _MASK)
    return h


def _binding(
    kind_name: str,
    name: str,
    params: dict[str, tuple[str, object]],
    fields: Iterable[plan_pb2.WireField],
    credential: str = "",
) -> plan_pb2.WireScanBinding:
    wire = _wire()
    pb, vocab = wire.pb, wire.vocab
    out = pb.WireScanBinding(kind_id=kind_id(kind_name), kind_name=kind_name, name=name)
    if credential:
        out.access.credential = credential
    for key in sorted(params):
        kind, value = params[key]
        param = out.params.add(key=key, tag=wire.member("PARAM_", kind))
        if kind in ("str", "bytes"):
            param.s = str(value)
        elif kind == "f64":
            param.f = float(value)
        else:
            param.i = int(value)
    out.schema.SetInParent()
    out.schema.fields.extend(fields)
    out.fingerprint = out.structural_id = fingerprint(kind_name, params)
    out.pushdown_gate.mode = vocab.GATE_SHAPED
    out.pushdown_gate.allowed_binary_ops = _COMPARISON_OPS
    out.pushdown_gate.allow_and_recurse = True
    out.pushdown_gate.allow_in_list = True
    out.pushdown_gate.require_stat_friendly_col = False
    out.snapshot_policy = vocab.SNAPSHOT_NONE
    out.orientation = vocab.SOURCE_KIND_COLUMNAR
    out.variant_tag = vocab.SOURCE_VARIANT_BINDING
    return out


def table_binding(path: str, table: str, fields: Iterable[plan_pb2.WireField] = ()) -> plan_pb2.WireScanBinding:
    """The binding of a read of the table `table` of the SQLite file `path`,
    whose columns are `fields` (none for the probe)."""
    params = {"path": ("str", _utf8(path, "path")), "table": ("str", _utf8(table, "table"))}
    return _binding(TABLE_KIND_NAME, f"sqlite:{path} table={table}", params, fields)


class Partition(NamedTuple):
    """A query read split into `num` ranges of the integer column `column`
    (polars' `partition_on` and `partition_num`); `range`, polars'
    `partition_range`, is the (low, high) whose cut points split it, None to
    cut between the column's minimum and maximum. The values are checked by
    the caller."""

    column: str
    num: int
    range: tuple[int, int] | None = None


def query_binding(
    path: str,
    query: str,
    args: Sequence[tuple[str, object]] = (),
    fields: Iterable[plan_pb2.WireField] = (),
    partition: Partition | None = None,
) -> plan_pb2.WireScanBinding:
    """The binding of a read of the query `query` over the SQLite file
    `path`, with the values `args` (`bind_args`), whose columns are `fields`,
    read in the ranges of `partition` when it is given."""
    params: dict[str, tuple[str, object]] = {
        "path": ("str", _utf8(path, "path")),
        "query": ("str", _utf8(query, "query")),
    }
    for i, arg in enumerate(args):
        params[f"arg.{i}"] = arg
    if partition is not None:
        _partition_params(params, partition)
    return _binding(QUERY_KIND_NAME, f"sqlite:{path} query", params, fields)


def _postgres_params(conn: PostgresConnection) -> dict[str, tuple[str, object]]:
    return {
        "host": ("str", _utf8(conn.host, "host")),
        "port": ("i64", conn.port),
        "database": ("str", _utf8(conn.database, "database")),
        "tls": ("str", conn.tls),
    }


def postgres_table_binding(
    conn: PostgresConnection, schema: str, table: str, fields: Iterable[plan_pb2.WireField] = ()
) -> plan_pb2.WireScanBinding:
    """The binding of a read of the table `schema`.`table` of the database
    `conn` names, whose columns are `fields` (none for the probe). It holds
    `conn`'s host, port, database and TLS mode and the name of its login, never
    its user or password."""
    params = _postgres_params(conn)
    params["schema"] = ("str", _utf8(schema, "schema"))
    params["table"] = ("str", _utf8(table, "table"))
    name = f"{conn.location()} table={schema}.{table}"
    return _binding(POSTGRES_TABLE_KIND_NAME, name, params, fields, conn.credential_name())


def _partition_params(params: dict[str, tuple[str, object]], partition: Partition) -> None:
    params["partition_column"] = ("str", _utf8(partition.column, "partition_on"))
    params["partition_num"] = ("i64", partition.num)
    if partition.range is not None:
        params["partition_lo"] = ("i64", partition.range[0])
        params["partition_hi"] = ("i64", partition.range[1])


def postgres_query_binding(
    conn: PostgresConnection,
    query: str,
    fields: Iterable[plan_pb2.WireField] = (),
    *,
    partition: Partition | None = None,
) -> plan_pb2.WireScanBinding:
    """The binding of a read of the query `query` over the database `conn`
    names, whose columns are `fields` (as `postgres_table_binding`), read in
    the ranges of `partition` when it is given."""
    params = _postgres_params(conn)
    params["query"] = ("str", _utf8(query, "query"))
    if partition is not None:
        _partition_params(params, partition)
    return _binding(POSTGRES_QUERY_KIND_NAME, f"{conn.location()} query", params, fields, conn.credential_name())


def _mysql_params(conn: MysqlConnection) -> dict[str, tuple[str, object]]:
    return {
        "host": ("str", _utf8(conn.host, "host")),
        "port": ("i64", conn.port),
        "database": ("str", _utf8(conn.database, "database")),
        "tls": ("str", conn.tls),
    }


def mysql_table_binding(
    conn: MysqlConnection, table: str, fields: Iterable[plan_pb2.WireField] = ()
) -> plan_pb2.WireScanBinding:
    """The binding of a read of the table `table` of the database `conn`
    names, whose columns are `fields` (none for the probe). It holds `conn`'s
    host, port, database and TLS mode and the name of its login, never its
    user or password."""
    params = _mysql_params(conn)
    params["table"] = ("str", _utf8(table, "table"))
    return _binding(MYSQL_TABLE_KIND_NAME, f"{conn.location()} table={table}", params, fields, conn.credential_name())


def mysql_query_binding(
    conn: MysqlConnection, query: str, fields: Iterable[plan_pb2.WireField] = ()
) -> plan_pb2.WireScanBinding:
    """The binding of a read of the query `query` over the database `conn`
    names, whose columns are `fields` (as `mysql_table_binding`)."""
    params = _mysql_params(conn)
    params["query"] = ("str", _utf8(query, "query"))
    return _binding(MYSQL_QUERY_KIND_NAME, f"{conn.location()} query", params, fields, conn.credential_name())


# ---- the probe ----------------------------------------------------------------------


def probe_envelope(binding: plan_pb2.WireScanBinding) -> plan_pb2.WirePlanEnvelope:
    """The plan that learns the columns of `binding` (which has none): a LIMIT
    0 over a scan of it, whose answer is an empty stream with the columns'
    schema, read without stepping the database. A binding with an `access`
    makes the envelope of format version 6, as every plan holding it is."""
    from ._plan._rel import ACCESS_FORMAT_VERSION, FORMAT_VERSION

    wire = _wire()
    version = ACCESS_FORMAT_VERSION if binding.HasField("access") else FORMAT_VERSION
    out = wire.pb.WirePlanEnvelope(format_version=version)
    out.plan.output_schema.SetInParent()
    out.plan.limit.n = 0
    out.plan.limit.offset = 0
    scan = out.plan.limit.child
    scan.output_schema.SetInParent()
    scan.scan.source.binding.CopyFrom(binding)
    scan.scan.has_schema = True
    scan.scan.schema.SetInParent()
    scan.scan.source_kind = wire.vocab.SOURCE_KIND_COLUMNAR
    return out


def learned_fields(schema: Iterable[object]) -> list[plan_pb2.WireField]:
    """The scan's fields for the columns of the probe's Arrow schema (each with
    a `name`, a `type` and `nullable`). A DECIMAL (`decimal128(p, s)`) carries
    its precision and scale and a `timestamp[us, tz=UTC]` its zone, as the
    engine's `Field.decimal128` and `Field.timestamp` encode them. A column of
    a type the scan does not read, and a name the result holds twice, are
    `UnsupportedOperation`."""
    wire = _wire()
    out = []
    seen = set()
    for column in schema:
        if column.name in seen:
            raise UnsupportedOperation(
                f"the database answered the column name '{column.name}' more than once, "
                "which a frame does not hold: give each its own name in the query "
                f"(for example `{column.name} AS {column.name}_2`)"
            )
        seen.add(column.name)
        text = str(column.type)
        decimal = _DECIMAL_TYPE.fullmatch(text)
        arrow = "decimal128" if decimal else "timestamp_us" if text == _UTC_TIMESTAMP else _ARROW_NAMES.get(text)
        if arrow is None:
            raise UnsupportedOperation(
                f"the database answered the column '{column.name}' as Arrow type {column.type}, "
                "which a scan of a database does not read: cast it in the query"
            )
        item = wire.field(column.name, wire.arrow_id(arrow), bool(column.nullable))
        if decimal:
            item.decimal_precision = int(decimal.group(1))
            item.decimal_scale = int(decimal.group(2))
        elif text == _UTC_TIMESTAMP:
            item.tz = "UTC"
        out.append(item)
    return out


def _probe(session: Session, binding: plan_pb2.WireScanBinding) -> list[plan_pb2.WireField]:
    result = session._plan_stream(probe_envelope(binding).SerializeToString())
    reader = result.to_reader()
    try:
        return learned_fields(reader.schema)
    finally:
        reader.close()


# ---- the frames ---------------------------------------------------------------------


def _frame(session: Session, binding: plan_pb2.WireScanBinding, columns: Sequence[str] | None) -> DataFrame:
    """The frame of a read with its columns learned; `columns` is the frame's
    own selection, in the order given."""
    key = f"{binding.name}#{binding.fingerprint:016x}"
    if binding.HasField("access"):
        key += "@" + binding.access.credential
    source = _encoder().binding_source(binding.SerializeToString())
    frame = _scan_frame(session, key, "database", binding.schema, source)
    return frame if columns is None else frame[list(columns)]


def _table_frame(session: Session, path: str, table: str, columns: Sequence[str] | None) -> DataFrame:
    fields = _probe(session, table_binding(path, table))
    return _frame(session, table_binding(path, table, fields), columns)


def _query_frame(session: Session, path: str, query: str, args: list[tuple[str, object]]) -> DataFrame:
    fields = _probe(session, query_binding(path, query, args))
    return _frame(session, query_binding(path, query, args, fields), None)


def _seal_login(session: Session, conn: PostgresConnection | MysqlConnection) -> None:
    """Makes the user and password of `conn` the session's value of its
    generated credential name, a password credential, before the probe: the
    library reads them from there when it connects."""
    session._seal_credential(_PasswordCredential(conn.credential_name(), user=conn.user, password=conn.password))


def _postgres_table_frame(
    session: Session, conn: PostgresConnection, schema: str, table: str, columns: Sequence[str] | None
) -> DataFrame:
    fields = _probe(session, postgres_table_binding(conn, schema, table))
    return _frame(session, postgres_table_binding(conn, schema, table, fields), columns)


def _postgres_query_frame(session: Session, conn: PostgresConnection, query: str) -> DataFrame:
    fields = _probe(session, postgres_query_binding(conn, query))
    return _frame(session, postgres_query_binding(conn, query, fields), None)


def _mysql_table_frame(
    session: Session, conn: MysqlConnection, table: str, columns: Sequence[str] | None
) -> DataFrame:
    fields = _probe(session, mysql_table_binding(conn, table))
    return _frame(session, mysql_table_binding(conn, table, fields), columns)


def _mysql_query_frame(session: Session, conn: MysqlConnection, query: str) -> DataFrame:
    fields = _probe(session, mysql_query_binding(conn, query))
    return _frame(session, mysql_query_binding(conn, query, fields), None)


def _no_params_on_mysql(reader: str, params: object) -> None:
    if params is not None:
        raise UnsupportedOperation(
            f"{reader}(params=...) is not read on MySQL, whose COM_QUERY takes no parameters: "
            "write the values into the query text"
        )


def _coerced(frame: DataFrame, coerce_float: bool) -> DataFrame:
    """`frame` with every DECIMAL column cast to float64 when `coerce_float`,
    pandas' reading of a database's decimals; the frame itself otherwise."""
    if not coerce_float:
        return frame
    decimals = {name: "float64" for name, dtype in frame.dtypes.items() if dtype == "decimal128"}
    return frame.astype(decimals) if decimals else frame


def _no_params_on_postgres(reader: str, params: object) -> None:
    if params is not None:
        raise UnsupportedOperation(
            f"{reader}(params=...) is not read on Postgres, which takes no parameters in a COPY: "
            "write the values into the query text"
        )


_REASONS = {
    "index_col": "is refused because komira frames have no index: read without it, then call set_index on the "
    "result of to_pandas()",
    "chunksize": "reads the result in chunks, which komira does not do here: run the frame with "
    ".materialize().to_reader(), which hands out batches",
    "parse_dates": "is not read: cast the column to a date or timestamp with astype",
    "dtype": "is not read: cast the columns with astype",
    "dtype_backend": "is not read: a frame's types are Arrow types until to_pandas(); leave dtype_backend out",
}


def _need_defaults(reader: str, arguments: Sequence[tuple[str, object]]) -> None:
    """Refuses the first of `arguments` (name, value) that is not its default."""
    for name, value in arguments:
        default = _NO_DEFAULT if name == "dtype_backend" else None
        if value is not default:
            raise UnsupportedOperation(f"{reader}({name}={value!r}) {_REASONS[name]}")


_COLUMNS_WITH_QUERY = (
    "read_sql(columns=...) names a query, not a table: "
    "columns applies to a table name only; select the columns in the query"
)


def _need_str(value: object, what: str) -> str:
    if not isinstance(value, str):
        raise TypeError(f"{what} must be a str, not {type(value).__name__}")
    return value


def _need_columns(columns: object) -> list[str] | None:
    if columns is None:
        return None
    if not isinstance(columns, (list, tuple)):
        raise TypeError(f"columns must be a list of column names, not {type(columns).__name__}")
    return [_need_str(name, "a column name") for name in columns]


def read_sql(
    sql: str,
    con: str,
    index_col: object = None,
    coerce_float: bool = True,
    params: list[object] | tuple[object, ...] | None = None,
    parse_dates: object = None,
    columns: list[str] | None = None,
    chunksize: int | None = None,
    dtype_backend: object = _NO_DEFAULT,
    dtype: object = None,
    *,
    session: Session | None = None,
) -> DataFrame:
    """A frame of what `sql` reads from the database `con` names, as pandas'
    `read_sql`: a name that is a table of the database is read as
    `read_sql_table` does, anything else is a query (`read_sql_query`), and
    with `params` always a query. `con` is `sqlite:///<path>` (relative to the
    working directory now), `sqlite:////<absolute path>` or `sqlite://<path>`,
    or `postgresql://<user>:<password>@<host>[:<port>]/<database>` (also
    `postgres://` and `postgresql+<driver>://`, with `?sslmode=verify-full`,
    the default, or `?sslmode=require`; a table is of the schema `public`),
    or `mysql://<user>:<password>@<host>[:<port>]/<database>` (also
    `mysql+<driver>://`, port 3306 by default, TLS always verified, no query
    parameter; a table is of the connection's database); another connection
    object or string is `UnsupportedOperation`. The
    columns are learned now, so a missing file or table, a text the database
    cannot prepare, and a file that is not a database raise here, and the rows
    are read when the frame runs. `columns` selects a table's columns in the
    order given and is refused with a query. `index_col`, `chunksize`,
    `parse_dates`, `dtype` and `dtype_backend` other than their defaults raise
    `UnsupportedOperation`, as does `params` on Postgres and MySQL.
    `coerce_float` (the default) casts every DECIMAL column to float64 after
    the read; `coerce_float=False` keeps DECIMAL."""
    _need_defaults(
        "read_sql",
        [
            ("index_col", index_col),
            ("parse_dates", parse_dates),
            ("chunksize", chunksize),
            ("dtype_backend", dtype_backend),
            ("dtype", dtype),
        ],
    )
    _need_str(sql, "sql")
    postgres = names_postgres(con)
    mysql = names_mysql(con)
    args = [] if postgres or mysql else bind_args(params, "read_sql")
    selected = _need_columns(columns)
    if postgres or mysql:
        if mysql:
            conn = parse_mysql_connection(con, "read_sql")
            _no_params_on_mysql("read_sql", params)
        else:
            conn = parse_postgres_connection(con, "read_sql")
            _no_params_on_postgres("read_sql", params)
        session = _session_of(session)
        _seal_login(session, conn)
        try:
            if mysql:
                return _coerced(_mysql_table_frame(session, conn, sql, selected), coerce_float)
            return _coerced(_postgres_table_frame(session, conn, "public", sql, selected), coerce_float)
        except KomiraError as e:
            if e.code != TABLE_NOT_FOUND:
                raise
        if selected is not None:
            raise UnsupportedOperation(_COLUMNS_WITH_QUERY)
        if mysql:
            return _coerced(_mysql_query_frame(session, conn, sql), coerce_float)
        return _coerced(_postgres_query_frame(session, conn, sql), coerce_float)
    path = parse_sqlite_connection(con, "read_sql")
    session = _session_of(session)
    if params is None:
        try:
            return _coerced(_table_frame(session, path, sql, selected), coerce_float)
        except KomiraError as e:
            if e.code != TABLE_NOT_FOUND:
                raise
    if selected is not None:
        raise UnsupportedOperation(_COLUMNS_WITH_QUERY)
    return _coerced(_query_frame(session, path, sql, args), coerce_float)


def read_sql_query(
    sql: str,
    con: str,
    index_col: object = None,
    coerce_float: bool = True,
    params: list[object] | tuple[object, ...] | None = None,
    parse_dates: object = None,
    chunksize: int | None = None,
    dtype: object = None,
    dtype_backend: object = _NO_DEFAULT,
    *,
    session: Session | None = None,
) -> DataFrame:
    """A frame of the rows of the query `sql`, in the database's own SQL, over
    the database `con` names (`read_sql` says how). The text is sent as
    written. On SQLite `params` is bound to its `?` placeholders by SQLite: a
    list or tuple of `int`, `float`, `str`, `bool`, `bytes`, `datetime.date`
    and naive `datetime.datetime`; on Postgres and MySQL `params` is refused,
    and the values are written into the text. Failures and the refused arguments are
    those of `read_sql`."""
    _need_defaults(
        "read_sql_query",
        [
            ("index_col", index_col),
            ("parse_dates", parse_dates),
            ("chunksize", chunksize),
            ("dtype", dtype),
            ("dtype_backend", dtype_backend),
        ],
    )
    _need_str(sql, "sql")
    if names_mysql(con):
        conn = parse_mysql_connection(con, "read_sql_query")
        _no_params_on_mysql("read_sql_query", params)
        session = _session_of(session)
        _seal_login(session, conn)
        return _coerced(_mysql_query_frame(session, conn, sql), coerce_float)
    if names_postgres(con):
        conn = parse_postgres_connection(con, "read_sql_query")
        _no_params_on_postgres("read_sql_query", params)
        session = _session_of(session)
        _seal_login(session, conn)
        return _coerced(_postgres_query_frame(session, conn, sql), coerce_float)
    args = bind_args(params, "read_sql_query")
    path = parse_sqlite_connection(con, "read_sql_query")
    session = _session_of(session)
    return _coerced(_query_frame(session, path, sql, args), coerce_float)


def read_sql_table(
    table_name: str,
    con: str,
    schema: str | None = None,
    index_col: object = None,
    coerce_float: bool = True,
    parse_dates: object = None,
    columns: list[str] | None = None,
    chunksize: int | None = None,
    dtype_backend: object = _NO_DEFAULT,
    *,
    session: Session | None = None,
) -> DataFrame:
    """A frame of the table `table_name` of the database `con` names
    (`read_sql` says how). On SQLite its name is matched without regard to
    ASCII case and `schema` other than None is `UnsupportedOperation`, as it
    is on MySQL, where the database of the connection is the only one read.
    On Postgres `schema` is the schema of the table (`public` when
    None) and both names are matched as written, with their case. `columns`
    selects columns in the order given. Failures and the other refused
    arguments are those of `read_sql`."""
    postgres = names_postgres(con)
    if schema is not None and not postgres:
        raise UnsupportedOperation(
            "read_sql_table(schema=...) is read on Postgres only; name the table without a schema"
        )
    _need_defaults(
        "read_sql_table",
        [
            ("index_col", index_col),
            ("parse_dates", parse_dates),
            ("chunksize", chunksize),
            ("dtype_backend", dtype_backend),
        ],
    )
    _need_str(table_name, "table_name")
    selected = _need_columns(columns)
    if postgres:
        where = "public" if schema is None else _need_str(schema, "schema")
        conn = parse_postgres_connection(con, "read_sql_table")
        session = _session_of(session)
        _seal_login(session, conn)
        return _coerced(_postgres_table_frame(session, conn, where, table_name, selected), coerce_float)
    if names_mysql(con):
        my = parse_mysql_connection(con, "read_sql_table")
        session = _session_of(session)
        _seal_login(session, my)
        return _coerced(_mysql_table_frame(session, my, table_name, selected), coerce_float)
    path = parse_sqlite_connection(con, "read_sql_table")
    session = _session_of(session)
    return _coerced(_table_frame(session, path, table_name, selected), coerce_float)


# ---- the writer ---------------------------------------------------------------------

_IF_EXISTS = {
    "fail": "create",
    "replace": "replace",
    "append": "append",
    "delete_rows": "delete_rows",
}

_METHODS = 'use method=None or method="multi"'


def to_sql(
    self: DataFrame,
    name: str,
    con: str,
    *,
    schema: str | None = None,
    if_exists: str = "fail",
    index: bool = True,
    index_label: object = None,
    chunksize: int | None = None,
    dtype: object = None,
    method: object = None,
) -> int:
    """Runs the frame's plan and writes all its rows to the table `name` of the
    database `con` names, as pandas' `to_sql`, and returns the number of rows
    written. `con` is a SQLite file, `sqlite:///<path>` (relative to the
    working directory now), `sqlite:////<absolute path>` or `sqlite://<path>`,
    or a Postgres server, `postgresql://<user>:<password>@<host>[:<port>]/<database>`
    (also `postgres://` and `postgresql+<driver>://`, the driver ignored) with
    `?sslmode=verify-full` (the default) or `?sslmode=require`; a connection
    object and any other string are `UnsupportedOperation`. The write is one
    transaction: all the rows or none, and a failed write leaves the table as
    it was, and removes a SQLite file it created. A Postgres login is sealed on
    the session under a name made of the user, host and database, and the plan
    holds that name, never the user or the password. `if_exists` is "fail"
    (the default: an existing table raises `DatabaseError`,
    `DATABASE_TABLE_EXISTS`), "replace" (drop the table, then create it),
    "append" or "delete_rows" (add the rows to the table, or delete its rows
    first; both create a missing table). The table is created with the type
    each column's type is written as in that database. A row a constraint of
    the table refuses, a column the table lacks and a column type the database
    cannot hold raise `DatabaseError` or `UnsupportedOperation` with the
    engine's code. `schema` names the Postgres schema ("public" when None) and
    is refused on a SQLite `con`, and when it is not a str, is empty or holds a
    NUL byte. `index` is accepted and changes nothing, since a frame has no
    index, and `chunksize` is accepted and changes nothing but speed.
    `index_label`, `dtype` and a `method` other than None and "multi" raise
    `UnsupportedOperation`, before the library is called and before any file
    or connection exists."""
    postgres = names_postgres(con)
    _need_str(name, "to_sql name")
    if name == "":
        raise unsupported("to_sql", "name", name, "name the table")
    _utf8(name, "to_sql name")
    if "\x00" in name:
        raise unsupported("to_sql", "name", name, "a table name holds no NUL byte")
    if not isinstance(if_exists, str):
        raise TypeError(f"to_sql if_exists must be a str, not {type(if_exists).__name__}")
    if if_exists not in _IF_EXISTS:
        raise unsupported("to_sql", "if_exists", if_exists, "use 'fail', 'replace', 'append' or 'delete_rows'")
    if schema is not None and not postgres:
        raise unsupported("to_sql", "schema", schema, "SQLite has no schemas: write the table without a schema")
    if postgres and schema is not None:
        _need_str(schema, "to_sql schema")
        if schema == "":
            raise unsupported("to_sql", "schema", schema, "name the schema, or leave it out for 'public'")
        _utf8(schema, "to_sql schema")
        if "\x00" in schema:
            raise unsupported("to_sql", "schema", schema, "a schema name holds no NUL byte")
    if not isinstance(index, bool):
        raise TypeError(f"to_sql index must be a bool, not {type(index).__name__}")
    if index_label is not None:
        raise unsupported(
            "to_sql", "index_label", index_label, "komira writes no index column, so none has a label: leave it out"
        )
    if chunksize is not None:
        if isinstance(chunksize, bool) or not isinstance(chunksize, int):
            raise TypeError(f"to_sql chunksize must be a positive int or None, not {type(chunksize).__name__}")
        if chunksize < 1:
            raise unsupported("to_sql", "chunksize", chunksize, "pass a positive int or None")
    if dtype is not None:
        raise UnsupportedOperation(
            "to_sql(dtype=...) is not supported: komira writes each column with the SQLite type of its "
            "own type: cast the column with astype instead"
        )
    if callable(method):
        raise UnsupportedOperation(
            f"to_sql(method=<{_type_name(method)}>) is not supported: komira runs no Python on the rows "
            f"it writes: {_METHODS}"
        )
    if method is not None and method != "multi":
        raise unsupported("to_sql", "method", method, _METHODS)
    if postgres:
        conn = parse_postgres_connection(con, "to_sql")
        session = self._session
        _seal_login(session, conn)
        return write_server_table(
            session,
            self._plan,
            self._sources,
            conn,
            "public" if schema is None else schema,
            name,
            _IF_EXISTS[if_exists],
        )
    path = parse_sqlite_connection(con, "to_sql", writing=True)
    return write_table(self._session, self._plan, self._sources, path, name, _IF_EXISTS[if_exists])


DataFrame.to_sql = to_sql  # type: ignore[attr-defined]
