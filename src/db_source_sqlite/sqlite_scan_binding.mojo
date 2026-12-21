# =============================================================================
# sqlite_scan_binding — the plan side of the two SQLite scan kinds: their names,
# descriptors, binding builders and identity corpora. Pure data: it opens no
# file.
# =============================================================================
#
# A SQLite scan is a binding of one of two kinds:
#
#   komira.sqlite.table   params {path, table}
#   komira.sqlite.query   params {path, query, arg.0, arg.1, ...,
#                                 [partition_column, partition_num,
#                                  [partition_lo, partition_hi]]}
#
# The params are typed, never a connection string: `path` is a file path (not a
# `file:` URI), `table` and `query` are text, and each `arg.<i>` is the ith
# value bound to the query's `?` placeholders (an int64, float64, bool, string,
# or bytes as lowercase hex). A query read split on an integer column carries
# that column (`partition_column`, text), the number of ranges
# (`partition_num`, an int64 of at least 1) and, when given, the range whose
# cut points split it (`partition_lo` <= `partition_hi`, int64s): they come
# together or not at all, and the table kind defines none of them. A param no
# kind defines is refused by name, so a new free-form key cannot ride in a
# plan.
#
# The binding's fingerprint is `db_binding_fingerprint`: every param is in it.
# Its schema is the columns the reader learned (empty only in the zero-row
# probe that learns them). Its pushdown gate is the conjunctive-comparison gate;
# the kind reads every row and the engine keeps the whole filter.
# =============================================================================

from arrow.schema import Schema
from db_source import (
    DATABASE_LOCATION_REFUSED,
    DB_PARAM_ARG_PREFIX,
    DB_PARAM_PARTITION_COLUMN,
    DB_PARAM_PARTITION_HI,
    DB_PARAM_PARTITION_LO,
    DB_PARAM_PARTITION_NUM,
    DB_PARAM_PATH,
    DB_PARAM_QUERY,
    DB_PARAM_TABLE,
    check_sqlite_path,
    db_arg_key,
    db_args_from_params,
    db_binding_fingerprint,
    db_hex_decode,
)
from db_sqlite import SqlitePartition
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
    ParamValue,
    ScanParams,
)


comptime SQLITE_TABLE_KIND_NAME: String = "komira.sqlite.table"
"""A scan of one table, every row. Its id is the FNV-1a/32 hash of the name:
238064540."""

comptime SQLITE_QUERY_KIND_NAME: String = "komira.sqlite.query"
"""A scan of one statement's result. Its id is the FNV-1a/32 hash of the name:
1131527260."""


def sqlite_table_kind_id() -> UInt32:
    return scan_kind_id(String(SQLITE_TABLE_KIND_NAME))


def sqlite_query_kind_id() -> UInt32:
    return scan_kind_id(String(SQLITE_QUERY_KIND_NAME))


def _gate() -> PushdownGate:
    return PushdownGate.conjunctive_comparison(require_stat_friendly_col=False)


def sqlite_table_descriptor() -> ScanKindDescriptor:
    """The table kind as the optimizer sees it: the conjunctive-comparison
    gate, columnar, no snapshot token, `path` and `table` required."""
    var required = List[String]()
    required.append(String(DB_PARAM_PATH))
    required.append(String(DB_PARAM_TABLE))
    return ScanKindDescriptor(
        kind_name=String(SQLITE_TABLE_KIND_NAME),
        gate=_gate(),
        orientation=SCAN_ORIENTATION_COLUMNAR,
        snapshot_policy=SNAPSHOT_NONE,
        required_params=required^,
    )


def sqlite_query_descriptor() -> ScanKindDescriptor:
    """The query kind as the optimizer sees it: as the table kind, with `path`
    and `query` required."""
    var required = List[String]()
    required.append(String(DB_PARAM_PATH))
    required.append(String(DB_PARAM_QUERY))
    return ScanKindDescriptor(
        kind_name=String(SQLITE_QUERY_KIND_NAME),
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
    """The int64 of `key`, which the caller found present."""
    var v = params.get(key)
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
) raises -> Optional[SqlitePartition]:
    """The partition of a query binding's params, or None when they hold no
    partition param."""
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
        return SqlitePartition(column, Int(num))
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
    return SqlitePartition(column, Int(num), lo=lo, hi=hi)


def _put_partition(mut params: ScanParams, partition: SqlitePartition):
    params.put_str(String(DB_PARAM_PARTITION_COLUMN), String(partition.column))
    params.put_i64(String(DB_PARAM_PARTITION_NUM), Int64(partition.num))
    if partition.lo:
        params.put_i64(String(DB_PARAM_PARTITION_LO), partition.lo.value())
        params.put_i64(String(DB_PARAM_PARTITION_HI), partition.hi.value())


def _refuse_unknown_keys(
    kind: String, params: ScanParams, query: Bool, other: String
) raises:
    for i in range(params.num_params()):
        var k = params.key_at(i)
        if k == String(DB_PARAM_PATH) or k == other:
            continue
        if query and k.startswith(String(DB_PARAM_ARG_PREFIX)):
            continue
        if query and _is_partition_key(k):
            continue
        raise _refused(
            kind,
            String("the param '") + k + String("' is not defined by this kind"),
        )


def _binding(
    kind: String, var name: String, var params: ScanParams, schema: Schema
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
    )


def _table_from_params(params: ScanParams, schema: Schema) raises -> ScanBinding:
    var kind = String(SQLITE_TABLE_KIND_NAME)
    _refuse_unknown_keys(kind, params, False, String(DB_PARAM_TABLE))
    var path = _require_str(kind, params, String(DB_PARAM_PATH))
    var table = _require_str(kind, params, String(DB_PARAM_TABLE))
    check_sqlite_path(path)
    if table == String(""):
        raise _refused(kind, String("the param 'table' is empty"))
    var out = ScanParams()
    out.put_str(String(DB_PARAM_PATH), String(path))
    out.put_str(String(DB_PARAM_TABLE), String(table))
    return _binding(
        kind, String("sqlite:") + path + String(" table=") + table, out^, schema
    )


def _query_from_params(params: ScanParams, schema: Schema) raises -> ScanBinding:
    var kind = String(SQLITE_QUERY_KIND_NAME)
    _refuse_unknown_keys(kind, params, True, String(DB_PARAM_QUERY))
    var path = _require_str(kind, params, String(DB_PARAM_PATH))
    var query = _require_str(kind, params, String(DB_PARAM_QUERY))
    check_sqlite_path(path)
    if query == String(""):
        raise _refused(kind, String("the param 'query' is empty"))
    var args = db_args_from_params(params)
    var out = ScanParams()
    out.put_str(String(DB_PARAM_PATH), String(path))
    out.put_str(String(DB_PARAM_QUERY), String(query))
    for i in range(len(args)):
        var tag = args[i].tag
        if tag == PARAM_U64:
            raise _refused(
                kind,
                String("the param '")
                + db_arg_key(i)
                + String(
                    "' must be an int64, float64, bool, string or bytes, not"
                    " a uint64"
                ),
            )
        if tag == PARAM_BYTES:
            _ = db_hex_decode(args[i].as_str())
        out.put(db_arg_key(i), args[i].copy())
    var partition = _partition_from_params(kind, params)
    if partition:
        _put_partition(out, partition.value())
    return _binding(kind, String("sqlite:") + path + String(" query"), out^, schema)


def sqlite_binding_from_params(
    kind_id: UInt32, params: ScanParams, schema: Schema
) raises -> ScanBinding:
    """The binding of the SQLite kind `kind_id` over `params`, validated and
    canonical: the fingerprint is `db_binding_fingerprint` of exactly the
    params kept, and `schema` is the learned columns.

    Raises:
        DATABASE_LOCATION_REFUSED: `kind_id` is no SQLite kind; a param the
            kind does not define; a required param missing or not text; an
            empty `table` or `query`; an empty path or a `file:` path; an
            `arg.<i>` key `db_args_from_params` refuses, a uint64 value, or
            bytes that are not lowercase hex; a partition param without the
            ones it comes with, of the wrong type, an empty column, a
            `partition_num` below 1, or `partition_lo` above
            `partition_hi`.
    """
    if kind_id == sqlite_table_kind_id():
        return _table_from_params(params, schema)
    if kind_id == sqlite_query_kind_id():
        return _query_from_params(params, schema)
    raise Error(
        String(DATABASE_LOCATION_REFUSED)
        + String(": decode: the kind id ")
        + String(kind_id)
        + String(" is not a SQLite scan kind")
    )


def sqlite_table_binding(
    path: String, table: String, schema: Schema
) raises -> ScanBinding:
    """The binding of a scan of `table` in the file `path`, over `schema`."""
    var params = ScanParams()
    params.put_str(String(DB_PARAM_PATH), String(path))
    params.put_str(String(DB_PARAM_TABLE), String(table))
    return sqlite_binding_from_params(sqlite_table_kind_id(), params, schema)


def sqlite_query_binding(
    path: String,
    query: String,
    args: List[ParamValue],
    schema: Schema,
    partition: Optional[SqlitePartition] = None,
) raises -> ScanBinding:
    """The binding of a scan of the result of `query` in the file `path`, with
    `args` bound to its placeholders in order, over `schema`; with
    `partition`, read in that partition's ranges."""
    var params = ScanParams()
    params.put_str(String(DB_PARAM_PATH), String(path))
    params.put_str(String(DB_PARAM_QUERY), String(query))
    for i in range(len(args)):
        params.put(db_arg_key(i), args[i].copy())
    if partition:
        _put_partition(params, partition.value())
    return sqlite_binding_from_params(sqlite_query_kind_id(), params, schema)


def sqlite_table_identity_corpus() raises -> ScanIdentityCorpus:
    """What makes two table scans different: the file and the table."""
    var c = ScanIdentityCorpus(sqlite_table_descriptor())
    var schema = Schema()
    c.add(
        String("baseline"),
        sqlite_table_binding("/data/shop.db", "orders", schema),
    )
    c.add(
        String("path"),
        sqlite_table_binding("/data/other.db", "orders", schema),
    )
    c.add(
        String("table"),
        sqlite_table_binding("/data/shop.db", "items", schema),
    )
    return c^


def _one_arg(v: ParamValue) -> List[ParamValue]:
    var out = List[ParamValue]()
    out.append(v.copy())
    return out^


def sqlite_query_identity_corpus() raises -> ScanIdentityCorpus:
    """What makes two query scans different: the file, the text, each bound
    value, its type, and how many there are; and the partition, its column,
    its number of ranges and its range."""
    var c = ScanIdentityCorpus(sqlite_query_descriptor())
    var schema = Schema()
    var sql = String("SELECT id FROM orders WHERE cents > ?")
    c.add(
        String("baseline"),
        sqlite_query_binding(
            "/data/shop.db", sql, _one_arg(ParamValue.of_i64(1000)), schema
        ),
    )
    c.add(
        String("path"),
        sqlite_query_binding(
            "/data/other.db", sql, _one_arg(ParamValue.of_i64(1000)), schema
        ),
    )
    c.add(
        String("query"),
        sqlite_query_binding(
            "/data/shop.db",
            String("SELECT id FROM orders WHERE cents >= ?"),
            _one_arg(ParamValue.of_i64(1000)),
            schema,
        ),
    )
    c.add(
        String("arg value"),
        sqlite_query_binding(
            "/data/shop.db", sql, _one_arg(ParamValue.of_i64(1001)), schema
        ),
    )
    c.add(
        String("arg type"),
        sqlite_query_binding(
            "/data/shop.db", sql, _one_arg(ParamValue.of_f64(1000.0)), schema
        ),
    )
    c.add(
        String("arg as bool"),
        sqlite_query_binding(
            "/data/shop.db", sql, _one_arg(ParamValue.of_bool(True)), schema
        ),
    )
    c.add(
        String("arg as int one"),
        sqlite_query_binding(
            "/data/shop.db", sql, _one_arg(ParamValue.of_i64(1)), schema
        ),
    )
    c.add(
        String("arg as text"),
        sqlite_query_binding(
            "/data/shop.db", sql, _one_arg(ParamValue.of_str("00ff")), schema
        ),
    )
    c.add(
        String("arg as bytes"),
        sqlite_query_binding(
            "/data/shop.db", sql, _one_arg(ParamValue.of_bytes("00ff")), schema
        ),
    )
    var two = _one_arg(ParamValue.of_i64(1000))
    two.append(ParamValue.of_i64(1000))
    c.add(
        String("arg count"),
        sqlite_query_binding("/data/shop.db", sql, two, schema),
    )
    var one = _one_arg(ParamValue.of_i64(1000))
    c.add(
        String("partition"),
        sqlite_query_binding(
            "/data/shop.db", sql, one, schema, Optional(SqlitePartition("id", 4))
        ),
    )
    c.add(
        String("partition column"),
        sqlite_query_binding(
            "/data/shop.db",
            sql,
            one,
            schema,
            Optional(SqlitePartition("cents", 4)),
        ),
    )
    c.add(
        String("partition num"),
        sqlite_query_binding(
            "/data/shop.db", sql, one, schema, Optional(SqlitePartition("id", 5))
        ),
    )
    c.add(
        String("partition range"),
        sqlite_query_binding(
            "/data/shop.db",
            sql,
            one,
            schema,
            Optional(SqlitePartition("id", 4, lo=Int64(0), hi=Int64(999))),
        ),
    )
    c.add(
        String("partition range hi"),
        sqlite_query_binding(
            "/data/shop.db",
            sql,
            one,
            schema,
            Optional(SqlitePartition("id", 4, lo=Int64(0), hi=Int64(1000))),
        ),
    )
    return c^


def sqlite_scan_identity_corpus() raises -> List[ScanIdentityCorpus]:
    """The corpus of each of the two kinds, table first, for core's identity
    audit."""
    var out = List[ScanIdentityCorpus]()
    out.append(sqlite_table_identity_corpus())
    out.append(sqlite_query_identity_corpus())
    return out^
