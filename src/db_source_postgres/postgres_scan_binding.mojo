# =============================================================================
# postgres_scan_binding — the plan side of the two Postgres scan kinds: their
# names, descriptors, binding builders and identity corpora. Pure data: it
# opens no connection.
# =============================================================================
#
# A Postgres scan is a binding of one of two kinds:
#
#   komira.postgres.table   params {host, port, database, tls, schema, table}
#   komira.postgres.query   params {host, port, database, tls, query,
#                                   [partition_column, partition_num,
#                                    [partition_lo, partition_hi]]}
#
# The params are typed, never a connection string: `host` and `database` are
# names (the location check refuses a user, a password, a path, a scheme or a
# query string in them), `port` is an int64 from 1 to 65535, `tls` is
# `verify-full` or `require`, `schema` and `table` are the table's names as
# written (their case is kept), and `query` is the database's own SQL, the one
# opaque text, never parsed. A query read split on an integer column of its
# result carries that column (`partition_column`, text), the number of ranges
# (`partition_num`, an int64 of at least 1) and, when given, the range whose
# cut points split it (`partition_lo` <= `partition_hi`, int64s), as the
# SQLite query kind does: they come together or not at all, and the table kind
# defines none of them. A param no kind defines, an `arg.<i>` among them, is
# refused by name: a query is read as written, with no bound values.
#
# The binding's `credential` is the name the session sealed the user and
# password under (the plan's `access.credential`); it is never a value. It
# moves the binding's identity (`ScanBinding.identity_hash`) and is not in the
# fingerprint, which is `db_binding_fingerprint` over the params alone.
#
# The binding's schema is the columns the probe learned (empty before it).
# Its pushdown gate is the conjunctive-comparison gate; the kind reads every
# row and the engine keeps the whole filter.
# =============================================================================

from arrow.schema import Schema
from db_source import (
    DATABASE_LOCATION_REFUSED,
    DB_PARAM_DATABASE,
    DB_PARAM_HOST,
    DB_PARAM_PARTITION_COLUMN,
    DB_PARAM_PARTITION_HI,
    DB_PARAM_PARTITION_LO,
    DB_PARAM_PARTITION_NUM,
    DB_PARAM_PORT,
    DB_PARAM_QUERY,
    DB_PARAM_SCHEMA,
    DB_PARAM_TABLE,
    DB_PARAM_TLS,
    check_server_location,
    db_binding_fingerprint,
)
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import (
    SCAN_ORIENTATION_COLUMNAR,
    SNAPSHOT_NONE,
    ScanBinding,
    scan_kind_id,
)
from scan_source.scan_identity_audit import ScanIdentityCorpus
from scan_source.scan_kind_registry import ScanKindDescriptor
from scan_source.scan_params import (
    PARAM_BOOL,
    PARAM_BYTES,
    PARAM_F64,
    PARAM_I64,
    PARAM_STR,
    PARAM_U64,
    ScanParams,
)

from db_source_postgres.postgres_split import PgPartition


comptime POSTGRES_TABLE_KIND_NAME: String = "komira.postgres.table"
"""A scan of one table, every row. Its id is the FNV-1a/32 hash of the name."""

comptime POSTGRES_QUERY_KIND_NAME: String = "komira.postgres.query"
"""A scan of one statement's result. Its id is the FNV-1a/32 hash of the
name."""


def postgres_table_kind_id() -> UInt32:
    return scan_kind_id(String(POSTGRES_TABLE_KIND_NAME))


def postgres_query_kind_id() -> UInt32:
    return scan_kind_id(String(POSTGRES_QUERY_KIND_NAME))


def _gate() -> PushdownGate:
    return PushdownGate.conjunctive_comparison(require_stat_friendly_col=False)


def _server_keys() -> List[String]:
    var keys = List[String]()
    keys.append(String(DB_PARAM_HOST))
    keys.append(String(DB_PARAM_PORT))
    keys.append(String(DB_PARAM_DATABASE))
    keys.append(String(DB_PARAM_TLS))
    return keys^


def postgres_table_descriptor() -> ScanKindDescriptor:
    """The table kind as the optimizer sees it: the conjunctive-comparison
    gate, columnar, no snapshot token, `host`, `port`, `database`, `tls`,
    `schema` and `table` required."""
    var required = _server_keys()
    required.append(String(DB_PARAM_SCHEMA))
    required.append(String(DB_PARAM_TABLE))
    return ScanKindDescriptor(
        kind_name=String(POSTGRES_TABLE_KIND_NAME),
        gate=_gate(),
        orientation=SCAN_ORIENTATION_COLUMNAR,
        snapshot_policy=SNAPSHOT_NONE,
        required_params=required^,
    )


def postgres_query_descriptor() -> ScanKindDescriptor:
    """The query kind as the optimizer sees it: as the table kind, with
    `host`, `port`, `database`, `tls` and `query` required."""
    var required = _server_keys()
    required.append(String(DB_PARAM_QUERY))
    return ScanKindDescriptor(
        kind_name=String(POSTGRES_QUERY_KIND_NAME),
        gate=_gate(),
        orientation=SCAN_ORIENTATION_COLUMNAR,
        snapshot_policy=SNAPSHOT_NONE,
        required_params=required^,
    )


def _tag_name(tag: UInt8) -> String:
    if tag == PARAM_I64:
        return String("an int64")
    if tag == PARAM_U64:
        return String("a uint64")
    if tag == PARAM_F64:
        return String("a float64")
    if tag == PARAM_BOOL:
        return String("a bool")
    if tag == PARAM_STR:
        return String("a string")
    return String("bytes")


def _refused(kind: String, reason: String) -> Error:
    return Error(
        String(DATABASE_LOCATION_REFUSED)
        + String(": decode ")
        + kind
        + String(": ")
        + reason
    )


def _require_str(kind: String, params: ScanParams, key: String) raises -> String:
    var v = params.get(key)
    if not v:
        raise _refused(kind, String("the param '") + key + String("' is missing"))
    if v.value().tag != PARAM_STR:
        raise _refused(
            kind,
            String("the param '")
            + key
            + String("' must be a string, not ")
            + _tag_name(v.value().tag),
        )
    return v.value().as_str()


def _require_i64(kind: String, params: ScanParams, key: String) raises -> Int64:
    var v = params.get(key)
    if not v:
        raise _refused(kind, String("the param '") + key + String("' is missing"))
    if v.value().tag != PARAM_I64:
        raise _refused(
            kind,
            String("the param '")
            + key
            + String("' must be an int64, not ")
            + _tag_name(v.value().tag),
        )
    return v.value().as_i64()


def _is_partition_key(k: String) -> Bool:
    return (
        k == String(DB_PARAM_PARTITION_COLUMN)
        or k == String(DB_PARAM_PARTITION_HI)
        or k == String(DB_PARAM_PARTITION_LO)
        or k == String(DB_PARAM_PARTITION_NUM)
    )


def _needs(kind: String, key: String, other: String) -> Error:
    return _refused(
        kind,
        String("the param '")
        + key
        + String("' needs the param '")
        + other
        + String("'"),
    )


def _partition_from_params(
    kind: String, params: ScanParams
) raises -> Optional[PgPartition]:
    """The partition of a query binding's params, or None when they hold no
    partition param. Each missing companion, wrong type and bad value is
    refused by name (DATABASE_LOCATION_REFUSED), as the SQLite query kind
    refuses it."""
    var column_key = String(DB_PARAM_PARTITION_COLUMN)
    var lo_key = String(DB_PARAM_PARTITION_LO)
    var hi_key = String(DB_PARAM_PARTITION_HI)
    var num_key = String(DB_PARAM_PARTITION_NUM)
    if not params.has(column_key):
        var others: List[String] = [hi_key, lo_key, num_key]
        for key in others:
            if params.has(key):
                raise _needs(kind, key, column_key)
        return None
    var column = _require_str(kind, params, column_key)
    if column == String(""):
        raise _refused(kind, String("the param 'partition_column' is empty"))
    if not params.has(num_key):
        raise _needs(kind, column_key, num_key)
    var num = _require_i64(kind, params, num_key)
    if num < 1:
        raise _refused(
            kind,
            String("the param 'partition_num' must be at least 1, not ")
            + String(num),
        )
    if params.has(lo_key) != params.has(hi_key):
        if params.has(lo_key):
            raise _needs(kind, lo_key, hi_key)
        raise _needs(kind, hi_key, lo_key)
    if not params.has(lo_key):
        return PgPartition(column^, Int(num))
    var lo = _require_i64(kind, params, lo_key)
    var hi = _require_i64(kind, params, hi_key)
    if lo > hi:
        raise _refused(
            kind,
            String("the param 'partition_lo' (")
            + String(lo)
            + String(") is above the param 'partition_hi' (")
            + String(hi)
            + String(")"),
        )
    return PgPartition(column^, Int(num), lo=lo, hi=hi)


def _put_partition(mut params: ScanParams, partition: PgPartition):
    params.put_str(String(DB_PARAM_PARTITION_COLUMN), String(partition.column))
    params.put_i64(String(DB_PARAM_PARTITION_NUM), Int64(partition.num))
    if partition.lo:
        params.put_i64(String(DB_PARAM_PARTITION_LO), partition.lo.value())
        params.put_i64(String(DB_PARAM_PARTITION_HI), partition.hi.value())


def _refuse_unknown_keys(
    kind: String, params: ScanParams, table: Bool
) raises:
    for i in range(params.num_params()):
        var k = params.key_at(i)
        if (
            k == String(DB_PARAM_HOST)
            or k == String(DB_PARAM_PORT)
            or k == String(DB_PARAM_DATABASE)
            or k == String(DB_PARAM_TLS)
        ):
            continue
        if table and (
            k == String(DB_PARAM_SCHEMA) or k == String(DB_PARAM_TABLE)
        ):
            continue
        if not table and (
            k == String(DB_PARAM_QUERY) or _is_partition_key(k)
        ):
            continue
        raise _refused(
            kind,
            String("the param '") + k + String("' is not defined by this kind"),
        )


def postgres_location(host: String, port: Int64, database: String) -> String:
    """`postgres://<host>:<port>/<database>`, the location every message and
    every login request names. Never a user or a password."""
    return (
        String("postgres://")
        + host
        + String(":")
        + String(port)
        + String("/")
        + database
    )


def _binding(
    kind: String,
    var name: String,
    var params: ScanParams,
    schema: Schema,
    var credential: String,
) -> ScanBinding:
    var fingerprint = db_binding_fingerprint(kind, params)
    return ScanBinding(
        kind_id=scan_kind_id(kind),
        kind_name=String(kind),
        name=name^,
        params=params^,
        schema=schema.copy(),
        fingerprint=fingerprint,
        structural_id=fingerprint,
        gate=_gate(),
        snapshot_policy=SNAPSHOT_NONE,
        snapshot_token=UInt64(0),
        orientation=SCAN_ORIENTATION_COLUMNAR,
        credential=credential^,
    )


def _table_from_params(
    params: ScanParams, schema: Schema, var credential: String
) raises -> ScanBinding:
    var kind = String(POSTGRES_TABLE_KIND_NAME)
    _refuse_unknown_keys(kind, params, True)
    var host = _require_str(kind, params, String(DB_PARAM_HOST))
    var port = _require_i64(kind, params, String(DB_PARAM_PORT))
    var database = _require_str(kind, params, String(DB_PARAM_DATABASE))
    var tls = _require_str(kind, params, String(DB_PARAM_TLS))
    var pg_schema = _require_str(kind, params, String(DB_PARAM_SCHEMA))
    var table = _require_str(kind, params, String(DB_PARAM_TABLE))
    check_server_location(kind, host, port, database, tls)
    if pg_schema == String(""):
        raise _refused(kind, String("the param 'schema' is empty"))
    if table == String(""):
        raise _refused(kind, String("the param 'table' is empty"))
    var out = ScanParams()
    out.put_str(String(DB_PARAM_HOST), String(host))
    out.put_i64(String(DB_PARAM_PORT), port)
    out.put_str(String(DB_PARAM_DATABASE), String(database))
    out.put_str(String(DB_PARAM_TLS), String(tls))
    out.put_str(String(DB_PARAM_SCHEMA), String(pg_schema))
    out.put_str(String(DB_PARAM_TABLE), String(table))
    var name = (
        postgres_location(host, port, database)
        + String(" table=")
        + pg_schema
        + String(".")
        + table
    )
    return _binding(kind, name^, out^, schema, credential^)


def _query_from_params(
    params: ScanParams, schema: Schema, var credential: String
) raises -> ScanBinding:
    var kind = String(POSTGRES_QUERY_KIND_NAME)
    _refuse_unknown_keys(kind, params, False)
    var host = _require_str(kind, params, String(DB_PARAM_HOST))
    var port = _require_i64(kind, params, String(DB_PARAM_PORT))
    var database = _require_str(kind, params, String(DB_PARAM_DATABASE))
    var tls = _require_str(kind, params, String(DB_PARAM_TLS))
    var query = _require_str(kind, params, String(DB_PARAM_QUERY))
    check_server_location(kind, host, port, database, tls)
    if query == String(""):
        raise _refused(kind, String("the param 'query' is empty"))
    var partition = _partition_from_params(kind, params)
    var out = ScanParams()
    out.put_str(String(DB_PARAM_HOST), String(host))
    out.put_i64(String(DB_PARAM_PORT), port)
    out.put_str(String(DB_PARAM_DATABASE), String(database))
    out.put_str(String(DB_PARAM_TLS), String(tls))
    out.put_str(String(DB_PARAM_QUERY), String(query))
    if partition:
        _put_partition(out, partition.value())
    var name = postgres_location(host, port, database) + String(" query")
    return _binding(kind, name^, out^, schema, credential^)


def postgres_binding_from_params(
    kind_id: UInt32,
    params: ScanParams,
    schema: Schema,
    credential: String = String(""),
) raises -> ScanBinding:
    """The binding of the Postgres kind `kind_id` over `params`, validated and
    canonical: the fingerprint is `db_binding_fingerprint` of exactly the
    params kept, `schema` is the learned columns and `credential` the name of
    the sealed login ("" when the caller has none yet).

    Raises:
        DATABASE_LOCATION_REFUSED: `kind_id` is no Postgres kind; a param the
            kind does not define (an `arg.<i>` too); a required param missing
            or of the wrong type; a host or database the location check
            refuses; a port outside 1 to 65535; a `tls` that is neither
            `verify-full` nor `require`; an empty `schema`, `table` or
            `query`; on the query kind, a partition param without its
            companions, an empty `partition_column`, a `partition_num` below
            1, or `partition_lo` above `partition_hi`.
    """
    if kind_id == postgres_table_kind_id():
        return _table_from_params(params, schema, String(credential))
    if kind_id == postgres_query_kind_id():
        return _query_from_params(params, schema, String(credential))
    raise Error(
        String(DATABASE_LOCATION_REFUSED)
        + String(": decode: the kind id ")
        + String(kind_id)
        + String(" is not a Postgres scan kind")
    )


def postgres_table_binding(
    host: String,
    port: Int64,
    database: String,
    tls: String,
    schema: String,
    table: String,
    credential: String,
    columns: Schema,
) raises -> ScanBinding:
    """The binding of a scan of `schema`.`table` at the server `host`:`port`,
    over `columns`, read under the credential named `credential`."""
    var params = ScanParams()
    params.put_str(String(DB_PARAM_HOST), String(host))
    params.put_i64(String(DB_PARAM_PORT), port)
    params.put_str(String(DB_PARAM_DATABASE), String(database))
    params.put_str(String(DB_PARAM_TLS), String(tls))
    params.put_str(String(DB_PARAM_SCHEMA), String(schema))
    params.put_str(String(DB_PARAM_TABLE), String(table))
    return postgres_binding_from_params(
        postgres_table_kind_id(), params, columns, credential
    )


def postgres_query_binding(
    host: String,
    port: Int64,
    database: String,
    tls: String,
    query: String,
    credential: String,
    columns: Schema,
    partition: Optional[PgPartition] = None,
) raises -> ScanBinding:
    """The binding of a scan of the result of `query` at the server
    `host`:`port`, over `columns`, read under the credential named
    `credential`, in the ranges of `partition` when it is given."""
    var params = ScanParams()
    params.put_str(String(DB_PARAM_HOST), String(host))
    params.put_i64(String(DB_PARAM_PORT), port)
    params.put_str(String(DB_PARAM_DATABASE), String(database))
    params.put_str(String(DB_PARAM_TLS), String(tls))
    params.put_str(String(DB_PARAM_QUERY), String(query))
    if partition:
        _put_partition(params, partition.value())
    return postgres_binding_from_params(
        postgres_query_kind_id(), params, columns, credential
    )


def postgres_table_identity_corpus() raises -> ScanIdentityCorpus:
    """What makes two table scans different: the host, the port, the database,
    the TLS mode, the schema and the table. The credential's name moves the
    binding's identity but not its fingerprint, so it is not an entry here
    (the corpus audit compares fingerprints); a test holds it apart."""
    var c = ScanIdentityCorpus(postgres_table_descriptor())
    var cols = Schema()
    var h = String("db.example.com")
    var d = String("crm")
    var v = String("verify-full")
    var u = String("uri.3f9a0c1d2b7e4a51")
    c.add(
        String("baseline"),
        postgres_table_binding(h, 5432, d, v, "public", "orders", u, cols),
    )
    c.add(
        String("host"),
        postgres_table_binding(
            "db2.example.com", 5432, d, v, "public", "orders", u, cols
        ),
    )
    c.add(
        String("port"),
        postgres_table_binding(h, 5433, d, v, "public", "orders", u, cols),
    )
    c.add(
        String("database"),
        postgres_table_binding(h, 5432, "erp", v, "public", "orders", u, cols),
    )
    c.add(
        String("tls"),
        postgres_table_binding(h, 5432, d, "require", "public", "orders", u, cols),
    )
    c.add(
        String("schema"),
        postgres_table_binding(h, 5432, d, v, "sales", "orders", u, cols),
    )
    c.add(
        String("table"),
        postgres_table_binding(h, 5432, d, v, "public", "items", u, cols),
    )
    return c^


def postgres_query_identity_corpus() raises -> ScanIdentityCorpus:
    """What makes two query scans different: the host, the port, the database,
    the TLS mode, the text, and the partition, its column, its number of
    ranges and its range (the credential's name: see the table corpus)."""
    var c = ScanIdentityCorpus(postgres_query_descriptor())
    var cols = Schema()
    var h = String("db.example.com")
    var d = String("crm")
    var v = String("verify-full")
    var u = String("uri.3f9a0c1d2b7e4a51")
    var sql = String("SELECT id FROM orders WHERE cents > 1000")
    c.add(
        String("baseline"),
        postgres_query_binding(h, 5432, d, v, sql, u, cols),
    )
    c.add(
        String("host"),
        postgres_query_binding("db2.example.com", 5432, d, v, sql, u, cols),
    )
    c.add(
        String("partition"),
        postgres_query_binding(
            h, 5432, d, v, sql, u, cols, Optional(PgPartition("id", 4))
        ),
    )
    c.add(
        String("partition column"),
        postgres_query_binding(
            h, 5432, d, v, sql, u, cols, Optional(PgPartition("cents", 4))
        ),
    )
    c.add(
        String("partition num"),
        postgres_query_binding(
            h, 5432, d, v, sql, u, cols, Optional(PgPartition("id", 5))
        ),
    )
    c.add(
        String("partition range"),
        postgres_query_binding(
            h,
            5432,
            d,
            v,
            sql,
            u,
            cols,
            Optional(PgPartition("id", 4, lo=Int64(0), hi=Int64(999))),
        ),
    )
    c.add(
        String("partition range hi"),
        postgres_query_binding(
            h,
            5432,
            d,
            v,
            sql,
            u,
            cols,
            Optional(PgPartition("id", 4, lo=Int64(0), hi=Int64(1000))),
        ),
    )
    c.add(
        String("port"),
        postgres_query_binding(h, 5433, d, v, sql, u, cols),
    )
    c.add(
        String("database"),
        postgres_query_binding(h, 5432, "erp", v, sql, u, cols),
    )
    c.add(
        String("tls"),
        postgres_query_binding(h, 5432, d, "require", sql, u, cols),
    )
    c.add(
        String("query"),
        postgres_query_binding(
            h, 5432, d, v, "SELECT id FROM orders WHERE cents >= 1000", u, cols
        ),
    )
    return c^


def postgres_scan_identity_corpus() raises -> List[ScanIdentityCorpus]:
    """The corpus of each of the two kinds, table first, for core's identity
    audit."""
    var out = List[ScanIdentityCorpus]()
    out.append(postgres_table_identity_corpus())
    out.append(postgres_query_identity_corpus())
    return out^
