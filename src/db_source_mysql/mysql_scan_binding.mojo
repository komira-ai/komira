# =============================================================================
# mysql_scan_binding — the plan side of the two MySQL scan kinds: their names,
# descriptors, binding builders and identity corpora. Pure data: it opens no
# connection.
# =============================================================================
#
# A MySQL scan is a binding of one of two kinds:
#
#   komira.mysql.table   params {host, port, database, tls, table}
#   komira.mysql.query   params {host, port, database, tls, query}
#
# The params are typed, never a connection string: `host` and `database` are
# names (the location check refuses a user, a password, a path, a scheme or a
# query string in them), `port` is an int64 from 1 to 65535, `tls` is always
# `verify-full` (a MySQL read never skips the certificate check), `table` is
# the table's name as written (its case is kept; a MySQL database is the
# connection's own, so there is no schema), and `query` is the database's own
# SQL, the one opaque text, never parsed. A param no kind defines, an
# `arg.<i>` among them, is refused by name: a query is read as written, with no
# bound values. The four partition keys are refused with their own code: a
# MySQL read is one split, because MySQL cannot share one snapshot between
# connections.
#
# The binding's `credential` is the name the session sealed the user and
# password under (the plan's `access.credential`); it is never a value. It
# moves the binding's identity (`ScanBinding.identity_hash`) and is not in the
# fingerprint, which is `db_binding_fingerprint` over the params alone.
#
# The binding's schema is the columns the probe learned (empty before it).
# Its pushdown gate is the conjunctive-comparison gate: the table kind offers
# the conjuncts it can write to the server (mysql_pushdown.mojo), and the
# engine keeps the whole filter above the scan.
# =============================================================================

from arrow.schema import Schema
from db_source import (
    DATABASE_LOCATION_REFUSED,
    DATABASE_PARTITION_UNSUPPORTED,
    DB_PARAM_DATABASE,
    DB_PARAM_HOST,
    DB_PARAM_PARTITION_COLUMN,
    DB_PARAM_PARTITION_HI,
    DB_PARAM_PARTITION_LO,
    DB_PARAM_PARTITION_NUM,
    DB_PARAM_PORT,
    DB_PARAM_QUERY,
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


comptime MYSQL_TABLE_KIND_NAME: String = "komira.mysql.table"
"""A scan of one table, every row. Its id is the FNV-1a/32 hash of the name."""

comptime MYSQL_QUERY_KIND_NAME: String = "komira.mysql.query"
"""A scan of one statement's result. Its id is the FNV-1a/32 hash of the
name."""


def mysql_table_kind_id() -> UInt32:
    return scan_kind_id(String(MYSQL_TABLE_KIND_NAME))


def mysql_query_kind_id() -> UInt32:
    return scan_kind_id(String(MYSQL_QUERY_KIND_NAME))


def _gate() -> PushdownGate:
    return PushdownGate.conjunctive_comparison(require_stat_friendly_col=False)


def _server_keys() -> List[String]:
    var keys = List[String]()
    keys.append(String(DB_PARAM_HOST))
    keys.append(String(DB_PARAM_PORT))
    keys.append(String(DB_PARAM_DATABASE))
    keys.append(String(DB_PARAM_TLS))
    return keys^


def mysql_table_descriptor() -> ScanKindDescriptor:
    """The table kind as the optimizer sees it: the conjunctive-comparison
    gate, columnar, no snapshot token, `host`, `port`, `database`, `tls`
    and `table` required."""
    var required = _server_keys()
    required.append(String(DB_PARAM_TABLE))
    return ScanKindDescriptor(
        kind_name=String(MYSQL_TABLE_KIND_NAME),
        gate=_gate(),
        orientation=SCAN_ORIENTATION_COLUMNAR,
        snapshot_policy=SNAPSHOT_NONE,
        required_params=required^,
    )


def mysql_query_descriptor() -> ScanKindDescriptor:
    """The query kind as the optimizer sees it: as the table kind, with
    `host`, `port`, `database`, `tls` and `query` required."""
    var required = _server_keys()
    required.append(String(DB_PARAM_QUERY))
    return ScanKindDescriptor(
        kind_name=String(MYSQL_QUERY_KIND_NAME),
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
        if table and k == String(DB_PARAM_TABLE):
            continue
        if not table and k == String(DB_PARAM_QUERY):
            continue
        if _is_partition_key(k):
            raise Error(
                String(DATABASE_PARTITION_UNSUPPORTED)
                + String(": decode ")
                + kind
                + String(": the param '")
                + k
                + String(
                    "' splits a read, and a MySQL read is one split: MySQL"
                    " cannot share one snapshot between connections"
                )
            )
        raise _refused(
            kind,
            String("the param '") + k + String("' is not defined by this kind"),
        )


def _check_location(
    kind: String, host: String, port: Int64, database: String, tls: String
) raises:
    check_server_location(kind, host, port, database, tls)
    if tls != String("verify-full"):
        raise _refused(
            kind,
            String("the param 'tls' is '")
            + tls
            + String("', and a MySQL read takes only 'verify-full'"),
        )


def mysql_location(host: String, port: Int64, database: String) -> String:
    """`mysql://<host>:<port>/<database>`, the location every message and
    every login request names, an IPv6 host in brackets. Never a user or a
    password."""
    var shown = host.copy()
    if ":" in host:
        shown = String("[") + host + String("]")
    return (
        String("mysql://")
        + shown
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
    var kind = String(MYSQL_TABLE_KIND_NAME)
    _refuse_unknown_keys(kind, params, True)
    var host = _require_str(kind, params, String(DB_PARAM_HOST))
    var port = _require_i64(kind, params, String(DB_PARAM_PORT))
    var database = _require_str(kind, params, String(DB_PARAM_DATABASE))
    var tls = _require_str(kind, params, String(DB_PARAM_TLS))
    var table = _require_str(kind, params, String(DB_PARAM_TABLE))
    _check_location(kind, host, port, database, tls)
    if table == String(""):
        raise _refused(kind, String("the param 'table' is empty"))
    var out = ScanParams()
    out.put_str(String(DB_PARAM_HOST), String(host))
    out.put_i64(String(DB_PARAM_PORT), port)
    out.put_str(String(DB_PARAM_DATABASE), String(database))
    out.put_str(String(DB_PARAM_TLS), String(tls))
    out.put_str(String(DB_PARAM_TABLE), String(table))
    var name = mysql_location(host, port, database) + String(" table=") + table
    return _binding(kind, name^, out^, schema, credential^)


def _query_from_params(
    params: ScanParams, schema: Schema, var credential: String
) raises -> ScanBinding:
    var kind = String(MYSQL_QUERY_KIND_NAME)
    _refuse_unknown_keys(kind, params, False)
    var host = _require_str(kind, params, String(DB_PARAM_HOST))
    var port = _require_i64(kind, params, String(DB_PARAM_PORT))
    var database = _require_str(kind, params, String(DB_PARAM_DATABASE))
    var tls = _require_str(kind, params, String(DB_PARAM_TLS))
    var query = _require_str(kind, params, String(DB_PARAM_QUERY))
    _check_location(kind, host, port, database, tls)
    if query == String(""):
        raise _refused(kind, String("the param 'query' is empty"))
    var out = ScanParams()
    out.put_str(String(DB_PARAM_HOST), String(host))
    out.put_i64(String(DB_PARAM_PORT), port)
    out.put_str(String(DB_PARAM_DATABASE), String(database))
    out.put_str(String(DB_PARAM_TLS), String(tls))
    out.put_str(String(DB_PARAM_QUERY), String(query))
    var name = mysql_location(host, port, database) + String(" query")
    return _binding(kind, name^, out^, schema, credential^)


def mysql_binding_from_params(
    kind_id: UInt32,
    params: ScanParams,
    schema: Schema,
    credential: String = String(""),
) raises -> ScanBinding:
    """The binding of the MySQL kind `kind_id` over `params`, validated and
    canonical: the fingerprint is `db_binding_fingerprint` of exactly the
    params kept, `schema` is the learned columns and `credential` the name of
    the sealed login ("" when the caller has none yet).

    Raises:
        DATABASE_LOCATION_REFUSED: `kind_id` is no MySQL kind; a param the
            kind does not define (an `arg.<i>` too); a required param missing
            or of the wrong type; a host or database the location check
            refuses; a port outside 1 to 65535; a `tls` that is not
            `verify-full`; an empty `table` or `query`.
        DATABASE_PARTITION_UNSUPPORTED: a partition key.
    """
    if kind_id == mysql_table_kind_id():
        return _table_from_params(params, schema, String(credential))
    if kind_id == mysql_query_kind_id():
        return _query_from_params(params, schema, String(credential))
    raise Error(
        String(DATABASE_LOCATION_REFUSED)
        + String(": decode: the kind id ")
        + String(kind_id)
        + String(" is not a MySQL scan kind")
    )


def mysql_table_binding(
    host: String,
    port: Int64,
    database: String,
    tls: String,
    table: String,
    credential: String,
    columns: Schema,
) raises -> ScanBinding:
    """The binding of a scan of `table` at the server `host`:`port`,
    over `columns`, read under the credential named `credential`."""
    var params = ScanParams()
    params.put_str(String(DB_PARAM_HOST), String(host))
    params.put_i64(String(DB_PARAM_PORT), port)
    params.put_str(String(DB_PARAM_DATABASE), String(database))
    params.put_str(String(DB_PARAM_TLS), String(tls))
    params.put_str(String(DB_PARAM_TABLE), String(table))
    return mysql_binding_from_params(
        mysql_table_kind_id(), params, columns, credential
    )


def mysql_query_binding(
    host: String,
    port: Int64,
    database: String,
    tls: String,
    query: String,
    credential: String,
    columns: Schema,
) raises -> ScanBinding:
    """The binding of a scan of the result of `query` at the server
    `host`:`port`, over `columns`, read under the credential named
    `credential`."""
    var params = ScanParams()
    params.put_str(String(DB_PARAM_HOST), String(host))
    params.put_i64(String(DB_PARAM_PORT), port)
    params.put_str(String(DB_PARAM_DATABASE), String(database))
    params.put_str(String(DB_PARAM_TLS), String(tls))
    params.put_str(String(DB_PARAM_QUERY), String(query))
    return mysql_binding_from_params(
        mysql_query_kind_id(), params, columns, credential
    )


def mysql_table_identity_corpus() raises -> ScanIdentityCorpus:
    """What makes two table scans different: the host, the port, the database
    and the table (the TLS mode is always `verify-full`). The credential's
    name moves the binding's identity but not its fingerprint, so it is not an
    entry here (the corpus audit compares fingerprints); a test holds it
    apart."""
    var c = ScanIdentityCorpus(mysql_table_descriptor())
    var cols = Schema()
    var h = String("db.example.com")
    var d = String("crm")
    var v = String("verify-full")
    var u = String("uri.3f9a0c1d2b7e4a51")
    c.add(
        String("baseline"),
        mysql_table_binding(h, 3306, d, v, "orders", u, cols),
    )
    c.add(
        String("host"),
        mysql_table_binding("db2.example.com", 3306, d, v, "orders", u, cols),
    )
    c.add(
        String("port"),
        mysql_table_binding(h, 3307, d, v, "orders", u, cols),
    )
    c.add(
        String("database"),
        mysql_table_binding(h, 3306, "erp", v, "orders", u, cols),
    )
    c.add(
        String("table"),
        mysql_table_binding(h, 3306, d, v, "items", u, cols),
    )
    return c^


def mysql_query_identity_corpus() raises -> ScanIdentityCorpus:
    """What makes two query scans different: the host, the port, the database
    and the text (the credential's name: see the table corpus)."""
    var c = ScanIdentityCorpus(mysql_query_descriptor())
    var cols = Schema()
    var h = String("db.example.com")
    var d = String("crm")
    var v = String("verify-full")
    var u = String("uri.3f9a0c1d2b7e4a51")
    var sql = String("SELECT id FROM orders WHERE cents > 1000")
    c.add(
        String("baseline"),
        mysql_query_binding(h, 3306, d, v, sql, u, cols),
    )
    c.add(
        String("host"),
        mysql_query_binding("db2.example.com", 3306, d, v, sql, u, cols),
    )
    c.add(
        String("port"),
        mysql_query_binding(h, 3307, d, v, sql, u, cols),
    )
    c.add(
        String("database"),
        mysql_query_binding(h, 3306, "erp", v, sql, u, cols),
    )
    c.add(
        String("query"),
        mysql_query_binding(
            h, 3306, d, v, "SELECT id FROM orders WHERE cents >= 1000", u, cols
        ),
    )
    return c^


def mysql_scan_identity_corpus() raises -> List[ScanIdentityCorpus]:
    """The corpus of each of the two kinds, table first, for core's identity
    audit."""
    var out = List[ScanIdentityCorpus]()
    out.append(mysql_table_identity_corpus())
    out.append(mysql_query_identity_corpus())
    return out^
