# db_source

What every database scan kind shares. A database scan is a `ScanBinding` whose
params name the database (`path` for a file, or `host`, `port`, `database`
and `tls` for a server; then `schema` and `table`, or `query`; then `arg.0`,
`arg.1`, ... for a query's bound values, and the `partition_*` keys of a
query read split on an integer column); this package holds the pieces of that
binding which do not depend on which database it is. The package reads no file
and opens no connection. The SQLite kinds are in `db_source_sqlite`.

- The codes, one per line:
  - `DATABASE_AUTH_FAILED`
  - `DATABASE_AUTH_METHOD_UNSUPPORTED`
  - `DATABASE_BUSY`
  - `DATABASE_CAST_FAILED`
  - `DATABASE_COLUMN_MISMATCH`
  - `DATABASE_COMMIT_UNKNOWN`
  - `DATABASE_CONSTRAINT_VIOLATED`
  - `DATABASE_FILE_NOT_A_DATABASE`
  - `DATABASE_LOCATION_REFUSED`
  - `DATABASE_PARTITION_UNSUPPORTED`
  - `DATABASE_PRIVILEGE_DENIED`
  - `DATABASE_PROTOCOL_UNSUPPORTED`
  - `DATABASE_QUERY_NOT_ONE_RESULT`
  - `DATABASE_SCHEMA_CHANGED`
  - `DATABASE_SERVER_ERROR`
  - `DATABASE_SNAPSHOT_UNAVAILABLE`
  - `DATABASE_TABLE_AMBIGUOUS`
  - `DATABASE_TABLE_EXISTS`
  - `DATABASE_TABLE_NOT_FOUND`
  - `DATABASE_TLS_REQUIRED`
  - `DATABASE_TLS_VERIFY_FAILED`
  - `DATABASE_TRANSPORT`
  - `DATABASE_TYPE_UNSUPPORTED`
  - `DATABASE_VALUE_TYPE_MISMATCH`
  - `DATABASE_VALUE_UNREPRESENTABLE`

  A message starts with its code, then `: `. The write codes
  (`DATABASE_CAST_FAILED`, `DATABASE_COLUMN_MISMATCH`,
  `DATABASE_COMMIT_UNKNOWN`, `DATABASE_CONSTRAINT_VIOLATED`,
  `DATABASE_PRIVILEGE_DENIED`, `DATABASE_TABLE_EXISTS`,
  `DATABASE_TYPE_UNSUPPORTED`) are raised by `db_sqlite`'s `SqliteTableWriter`,
  which spells them as literals because `db_source` is not one of its
  dependencies.
- The param keys, one per line:
  - `DB_PARAM_ARG_PREFIX`
  - `DB_PARAM_DATABASE`
  - `DB_PARAM_HOST`
  - `DB_PARAM_PARTITION_COLUMN` (`partition_column`)
  - `DB_PARAM_PARTITION_HI` (`partition_hi`)
  - `DB_PARAM_PARTITION_LO` (`partition_lo`)
  - `DB_PARAM_PARTITION_NUM` (`partition_num`)
  - `DB_PARAM_PATH`
  - `DB_PARAM_PORT`
  - `DB_PARAM_QUERY`
  - `DB_PARAM_SCHEMA`
  - `DB_PARAM_TABLE`
  - `DB_PARAM_TLS`

  `db_arg_key(i)` is `arg.<i>`; `db_arg_index` reads an
  index back (-1 for a key that is not an argument key) and refuses a
  malformed one; `db_args_from_params` returns the values in index order and
  refuses a gap. A bytes value is a `PARAM_BYTES` param holding lowercase hex:
  `db_hex_encode` and `db_hex_decode`.
- `db_binding_fingerprint(kind_name, params)` is the binding's fingerprint: the
  FNV-1a hash of the kind name folded with every param in sorted-key order.
  The Python package computes the same number.
- `check_schema_unchanged(learned, now, location)` raises
  `DATABASE_SCHEMA_CHANGED` for the first column the binding learned that the
  database no longer has, or has with another Arrow type, or else the first
  column the database has and the binding did not learn.
- `check_server_location(kind, host, port, database, tls)` raises
  `DATABASE_LOCATION_REFUSED` for an empty host or database, one holding
  `@`, `/`, `?`, `#`, `=` or a space or starting with a URL scheme (an IPv6
  address such as `fd00::1`, which holds two or more `:`, is not one), a port
  outside 1 to 65535, or a tls mode other than `verify-full` or `require`.
  It checks host, port, database, tls in that order and never quotes the
  value it refused.
- `check_sqlite_path(path)` raises `DATABASE_LOCATION_REFUSED` for an empty
  path and for one that starts with `file:`.

## Examples

The values of a parametrized query ride in `arg.<i>` params; read back, they
are in index order even though the params are sorted as text:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from db_source import (
    DB_PARAM_PATH,
    db_arg_key,
    db_args_from_params,
    db_binding_fingerprint,
    db_hex_decode,
    db_hex_encode,
)
from scan_source.scan_params import PARAM_BYTES, PARAM_I64, ParamValue, ScanParams

var params = ScanParams()
params.put_str(String(DB_PARAM_PATH), "/data/shop.db")
params.put_str("query", "SELECT id FROM orders WHERE cents > ? AND paid = ?")
for i in range(11):
    params.put_i64(db_arg_key(i), Int64(100 + i))
var raw: List[UInt8] = [0, 255]
params.put(db_arg_key(11), ParamValue.of_bytes(db_hex_encode(raw)))

var args = db_args_from_params(params)
assert_equal(len(args), 12)
assert_equal(args[2].tag, PARAM_I64)
assert_equal(args[10].as_i64(), Int64(110))  # `arg.10` sorts before `arg.2` as text
assert_equal(args[11].tag, PARAM_BYTES)
var bytes = db_hex_decode(args[11].as_str())
assert_equal(bytes[0], UInt8(0))
assert_equal(bytes[1], UInt8(255))

# The same params and kind give the same fingerprint, in any process.
assert_equal(
    db_binding_fingerprint("komira.sqlite.query", params),
    db_binding_fingerprint("komira.sqlite.query", params.copy()),
)
```

A binding whose database changed between learning its columns and reading is
refused with the first difference named, and a `file:` path never reaches
SQLite:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema
from db_source import check_schema_unchanged, check_sqlite_path

var learned = Schema.from_fields_2(
    Field("id", ArrowType.INT64, True), Field("region", ArrowType.STRING, True)
)
var now = Schema.from_fields_2(
    Field("id", ArrowType.INT64, True), Field("region", ArrowType.INT64, True)
)
check_schema_unchanged(learned, learned, "sqlite:/data/shop.db table=orders")
var message = String("")
try:
    check_schema_unchanged(learned, now, "sqlite:/data/shop.db table=orders")
except e:
    message = String(e)
assert_equal(
    message,
    "DATABASE_SCHEMA_CHANGED: read sqlite:/data/shop.db table=orders"
    " column=region: the reader learned string and the database now has int64",
)

var refused = String("")
try:
    check_sqlite_path("file:shop.db?mode=rwc")
except e:
    refused = String(e)
assert_equal(
    refused,
    "DATABASE_LOCATION_REFUSED: open sqlite:file:shop.db?mode=rwc: a path that"
    " starts with 'file:' is a SQLite URI, which komira does not read",
)
```

A server location is checked before a connection is made; the message names
the param and never the value:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from db_source import check_server_location

check_server_location("komira.postgres.table", "db.internal", 5432, "shop", "verify-full")
var refused = String("")
try:
    check_server_location("komira.postgres.table", "db@internal", 5432, "shop", "require")
except e:
    refused = String(e)
assert_equal(
    refused,
    "DATABASE_LOCATION_REFUSED: decode komira.postgres.table: the param 'host'"
    " holds '@', which komira refuses in a host",
)
```
