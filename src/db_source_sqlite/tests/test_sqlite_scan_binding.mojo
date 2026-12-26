# The plan side of the two SQLite kinds: their ids and names, descriptors,
# the bindings the builders make (golden fingerprints, names, canonical
# params, the learned schema), and every refusal of a param the kinds do not
# define, a param of the wrong type, a `file:` or empty path, an empty table
# or query, a gap in the `arg.<i>` keys and a bad bound value. Each refusal is
# asserted by its full message.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema
from db_source import db_arg_key
from db_source_sqlite import (
    SQLITE_QUERY_KIND_NAME,
    SQLITE_TABLE_KIND_NAME,
    sqlite_binding_from_params,
    sqlite_query_binding,
    sqlite_query_descriptor,
    sqlite_query_kind_id,
    sqlite_table_binding,
    sqlite_table_descriptor,
    sqlite_table_kind_id,
)
from scan_source.pushdown_gate import (
    GATE_OPS_COMPARISON,
    GATE_SHAPED,
)
from scan_source.scan_binding import (
    SCAN_LEGACY_SOURCE_TYPE_NONE,
    SCAN_ORIENTATION_COLUMNAR,
    SNAPSHOT_NONE,
)
from scan_source.scan_kind_registry import ScanKindDescriptor
from scan_source.scan_params import (
    PARAM_BYTES,
    PARAM_I64,
    ParamValue,
    ScanParams,
)

comptime _QUERY_TEXT = "SELECT id FROM orders WHERE cents > ? AND paid = ?"


def _schema() -> Schema:
    return Schema.from_fields_2(
        Field("id", ArrowType.INT64, True), Field("region", ArrowType.STRING, True)
    )


def _error(kind_id: UInt32, params: ScanParams) -> String:
    try:
        _ = sqlite_binding_from_params(kind_id, params, Schema())
    except e:
        return String(e)
    return String("<no error>")


def _table_params() -> ScanParams:
    var p = ScanParams()
    p.put_str("path", "/data/shop.db")
    p.put_str("table", "orders")
    return p^


def _query_params() -> ScanParams:
    var p = ScanParams()
    p.put_str("path", "/data/shop.db")
    p.put_str("query", _QUERY_TEXT)
    return p^


def _golden_args() -> List[ParamValue]:
    var args = List[ParamValue]()
    args.append(ParamValue.of_i64(1000))
    args.append(ParamValue.of_bool(True))
    args.append(ParamValue.of_f64(2.5))
    args.append(ParamValue.of_bytes("00ff"))
    args.append(ParamValue.of_str("2026-12-01"))
    return args^


def test_kind_ids_and_names_are_the_wire_numbers() raises:
    assert_equal(SQLITE_TABLE_KIND_NAME, "komira.sqlite.table")
    assert_equal(SQLITE_QUERY_KIND_NAME, "komira.sqlite.query")
    assert_equal(sqlite_table_kind_id(), UInt32(238064540))
    assert_equal(sqlite_query_kind_id(), UInt32(1131527260))
    assert_equal(sqlite_table_descriptor().kind_id, UInt32(238064540))
    assert_equal(sqlite_query_descriptor().kind_id, UInt32(1131527260))
    assert_equal(sqlite_table_descriptor().kind_name, "komira.sqlite.table")
    assert_equal(sqlite_query_descriptor().kind_name, "komira.sqlite.query")


def test_descriptors_carry_the_gate_and_policy_of_the_contract() raises:
    var descriptors = List[ScanKindDescriptor]()
    descriptors.append(sqlite_table_descriptor())
    descriptors.append(sqlite_query_descriptor())
    for i in range(2):
        ref d = descriptors[i]
        assert_equal(d.gate.mode, GATE_SHAPED)
        assert_equal(d.gate.allowed_binary_ops, GATE_OPS_COMPARISON)
        assert_true(d.gate.allow_and_recurse)
        assert_true(d.gate.allow_in_list)
        assert_false(d.gate.require_stat_friendly_col)
        assert_equal(d.orientation, SCAN_ORIENTATION_COLUMNAR)
        assert_equal(d.snapshot_policy, SNAPSHOT_NONE)


def test_table_binding_has_the_golden_fingerprint_and_its_fields() raises:
    var b = sqlite_table_binding("/data/shop.db", "orders", _schema())
    assert_equal(b.fingerprint, UInt64(10332199026015634786))
    assert_equal(b.structural_id, UInt64(10332199026015634786))
    assert_equal(b.kind_id, UInt32(238064540))
    assert_equal(b.kind_name, "komira.sqlite.table")
    assert_equal(b.name, "sqlite:/data/shop.db table=orders")
    assert_equal(b.params.num_params(), 2)
    assert_equal(b.params.get_str("path"), "/data/shop.db")
    assert_equal(b.params.get_str("table"), "orders")
    assert_equal(b.schema.num_columns(), 2)
    assert_equal(b.schema.field_name(1), "region")
    assert_equal(b.snapshot_policy, SNAPSHOT_NONE)
    assert_equal(b.snapshot_token, UInt64(0))
    assert_equal(b.orientation, SCAN_ORIENTATION_COLUMNAR)
    assert_equal(b.legacy_source_type, SCAN_LEGACY_SOURCE_TYPE_NONE)
    assert_equal(b.pushdown_gate.mode, GATE_SHAPED)
    assert_false(b.pushdown_gate.require_stat_friendly_col)


def test_query_binding_has_the_golden_fingerprint_with_every_arg_type() raises:
    var b = sqlite_query_binding(
        "/data/shop.db", _QUERY_TEXT, _golden_args(), Schema()
    )
    assert_equal(b.fingerprint, UInt64(4212582437346799324))
    assert_equal(b.structural_id, UInt64(4212582437346799324))
    assert_equal(b.kind_id, UInt32(1131527260))
    assert_equal(b.kind_name, "komira.sqlite.query")
    assert_equal(b.name, "sqlite:/data/shop.db query")
    assert_equal(b.params.num_params(), 7)
    assert_equal(b.schema.num_columns(), 0)
    var bytes_arg = b.params.get(db_arg_key(3))
    assert_true(Bool(bytes_arg))
    assert_equal(bytes_arg.value().tag, PARAM_BYTES)
    assert_equal(bytes_arg.value().as_str(), "00ff")
    var int_arg = b.params.get(db_arg_key(0))
    assert_equal(int_arg.value().tag, PARAM_I64)


def test_the_builder_from_params_agrees_with_the_typed_builders() raises:
    var from_params = sqlite_binding_from_params(
        sqlite_table_kind_id(), _table_params(), _schema()
    )
    assert_equal(from_params.fingerprint, UInt64(10332199026015634786))
    var q = _query_params()
    var args = _golden_args()
    for i in range(len(args)):
        q.put(db_arg_key(i), args[i].copy())
    var query = sqlite_binding_from_params(
        sqlite_query_kind_id(), q, Schema()
    )
    assert_equal(query.fingerprint, UInt64(4212582437346799324))
    assert_equal(query.params.render(), q.render())


def test_the_binding_is_canonical_whatever_order_params_were_put_in() raises:
    var reversed = ScanParams()
    reversed.put_str("table", "orders")
    reversed.put_str("path", "/data/shop.db")
    var b = sqlite_binding_from_params(
        sqlite_table_kind_id(), reversed, Schema()
    )
    assert_equal(b.fingerprint, UInt64(10332199026015634786))
    assert_equal(b.params.key_at(0), "path")
    assert_equal(b.params.key_at(1), "table")


def test_more_than_ten_args_keep_their_values() raises:
    var args = List[ParamValue]()
    for i in range(12):
        args.append(ParamValue.of_i64(Int64(100 + i)))
    var b = sqlite_query_binding("/data/shop.db", "SELECT ?", args, Schema())
    assert_equal(b.params.num_params(), 14)
    for i in range(12):
        assert_equal(b.params.get_i64(db_arg_key(i)), Int64(100 + i))


def test_the_learned_schema_is_carried_and_not_part_of_the_fingerprint() raises:
    var empty = sqlite_table_binding("/data/shop.db", "orders", Schema())
    var learned = sqlite_table_binding("/data/shop.db", "orders", _schema())
    assert_equal(empty.schema.num_columns(), 0)
    assert_equal(learned.schema.num_columns(), 2)
    assert_equal(empty.fingerprint, learned.fingerprint)


def test_wire_has_no_connection_string_field() raises:
    """The params the kinds define are exactly the typed keys: the descriptors
    require them, the builders accept them, and every other key is refused,
    however it is spelled or typed."""
    var table_required = sqlite_table_descriptor().required_params.copy()
    assert_equal(len(table_required), 2)
    assert_equal(table_required[0], "path")
    assert_equal(table_required[1], "table")
    var query_required = sqlite_query_descriptor().required_params.copy()
    assert_equal(len(query_required), 2)
    assert_equal(query_required[0], "path")
    assert_equal(query_required[1], "query")

    var candidates: List[String] = [
        "path", "table", "query", "arg.0", "arg.1", "dsn", "uri", "url",
        "connection_string", "connection", "database", "db", "file", "host",
        "port", "user", "password", "options", "mode", "schema", "collation",
        "partition_on", "estimated_rows", "limit",
    ]
    var table_accepts = List[String]()
    var query_accepts = List[String]()
    for i in range(len(candidates)):
        var key = candidates[i]
        var t = _table_params()
        t.put_str(key, "orders")
        if _error(sqlite_table_kind_id(), t) == "<no error>":
            table_accepts.append(key)
        var q = _query_params()
        q.put_str(key, "orders")
        if key == "arg.1":
            q.put_str("arg.0", "first")
        if _error(sqlite_query_kind_id(), q) == "<no error>":
            query_accepts.append(key)
    # Putting `path` or `table` again only overwrites its value.
    assert_equal(len(table_accepts), 2)
    assert_equal(table_accepts[0], "path")
    assert_equal(table_accepts[1], "table")
    assert_equal(len(query_accepts), 4)
    assert_equal(query_accepts[0], "path")
    assert_equal(query_accepts[1], "query")
    assert_equal(query_accepts[2], "arg.0")
    assert_equal(query_accepts[3], "arg.1")


def test_a_free_form_key_is_refused_by_name() raises:
    var t = _table_params()
    t.put_str("connection_string", "sqlite:///shop.db")
    assert_equal(
        _error(sqlite_table_kind_id(), t),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'connection_string' is not defined by this kind",
    )
    var q = _query_params()
    q.put_str("dsn", "sqlite:///shop.db")
    assert_equal(
        _error(sqlite_query_kind_id(), q),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.query: the param"
        " 'dsn' is not defined by this kind",
    )


def test_each_kind_refuses_the_others_param() raises:
    var table_with_query = _table_params()
    table_with_query.put_str("query", "SELECT 1")
    assert_equal(
        _error(sqlite_table_kind_id(), table_with_query),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'query' is not defined by this kind",
    )
    var table_with_arg = _table_params()
    table_with_arg.put_i64("arg.0", Int64(1))
    assert_equal(
        _error(sqlite_table_kind_id(), table_with_arg),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'arg.0' is not defined by this kind",
    )
    var query_with_table = _query_params()
    query_with_table.put_str("table", "orders")
    assert_equal(
        _error(sqlite_query_kind_id(), query_with_table),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.query: the param"
        " 'table' is not defined by this kind",
    )


def test_a_file_path_and_an_empty_path_are_refused() raises:
    var file_path = ScanParams()
    file_path.put_str("path", "file:shop.db?mode=rwc")
    file_path.put_str("table", "orders")
    assert_equal(
        _error(sqlite_table_kind_id(), file_path),
        "DATABASE_LOCATION_REFUSED: open sqlite:file:shop.db?mode=rwc: a path"
        " that starts with 'file:' is a SQLite URI, which komira does not"
        " read",
    )
    var query_file = ScanParams()
    query_file.put_str("path", "file:shop.db")
    query_file.put_str("query", "SELECT 1")
    assert_equal(
        _error(sqlite_query_kind_id(), query_file),
        "DATABASE_LOCATION_REFUSED: open sqlite:file:shop.db: a path that"
        " starts with 'file:' is a SQLite URI, which komira does not read",
    )
    var empty_path = ScanParams()
    empty_path.put_str("path", "")
    empty_path.put_str("table", "orders")
    assert_equal(
        _error(sqlite_table_kind_id(), empty_path),
        "DATABASE_LOCATION_REFUSED: open sqlite:: the path is empty",
    )


def test_an_empty_table_and_an_empty_query_are_refused() raises:
    var t = ScanParams()
    t.put_str("path", "/data/shop.db")
    t.put_str("table", "")
    assert_equal(
        _error(sqlite_table_kind_id(), t),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'table' is empty",
    )
    var q = ScanParams()
    q.put_str("path", "/data/shop.db")
    q.put_str("query", "")
    assert_equal(
        _error(sqlite_query_kind_id(), q),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.query: the param"
        " 'query' is empty",
    )


def test_a_missing_param_and_a_wrong_tag_are_refused() raises:
    var no_path = ScanParams()
    no_path.put_str("table", "orders")
    assert_equal(
        _error(sqlite_table_kind_id(), no_path),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'path' is missing",
    )
    var no_table = ScanParams()
    no_table.put_str("path", "/data/shop.db")
    assert_equal(
        _error(sqlite_table_kind_id(), no_table),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'table' is missing",
    )
    var no_query = ScanParams()
    no_query.put_str("path", "/data/shop.db")
    assert_equal(
        _error(sqlite_query_kind_id(), no_query),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.query: the param"
        " 'query' is missing",
    )
    var path_int = ScanParams()
    path_int.put_i64("path", Int64(7))
    path_int.put_str("table", "orders")
    assert_equal(
        _error(sqlite_table_kind_id(), path_int),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'path' must be a string, not an int64",
    )
    var table_bool = ScanParams()
    table_bool.put_str("path", "/data/shop.db")
    table_bool.put_bool("table", True)
    assert_equal(
        _error(sqlite_table_kind_id(), table_bool),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'table' must be a string, not a bool",
    )
    var query_bytes = ScanParams()
    query_bytes.put_str("path", "/data/shop.db")
    query_bytes.put("query", ParamValue.of_bytes("00"))
    assert_equal(
        _error(sqlite_query_kind_id(), query_bytes),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.query: the param"
        " 'query' must be a string, not bytes",
    )
    var path_float = ScanParams()
    path_float.put_f64("path", 1.5)
    path_float.put_str("table", "orders")
    assert_equal(
        _error(sqlite_table_kind_id(), path_float),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'path' must be a string, not a float64",
    )
    var path_u64 = ScanParams()
    path_u64.put_u64("path", UInt64(7))
    path_u64.put_str("table", "orders")
    assert_equal(
        _error(sqlite_table_kind_id(), path_u64),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'path' must be a string, not a uint64",
    )


def test_an_arg_gap_and_a_bad_arg_are_refused() raises:
    var gap = _query_params()
    gap.put_i64("arg.0", Int64(1))
    gap.put_i64("arg.2", Int64(3))
    assert_equal(
        _error(sqlite_query_kind_id(), gap),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.1' is"
        " missing: argument keys run from 'arg.0' without a gap",
    )
    var zero = _query_params()
    zero.put_i64("arg.00", Int64(1))
    assert_equal(
        _error(sqlite_query_kind_id(), zero),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.00' has a"
        " leading zero in its index",
    )
    var u64 = _query_params()
    u64.put_u64("arg.0", UInt64(1))
    assert_equal(
        _error(sqlite_query_kind_id(), u64),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.query: the param"
        " 'arg.0' must be an int64, float64, bool, string or bytes, not a"
        " uint64",
    )
    var odd = _query_params()
    odd.put("arg.0", ParamValue.of_bytes("abc"))
    assert_equal(
        _error(sqlite_query_kind_id(), odd),
        "DATABASE_LOCATION_REFUSED: decode bytes: the hex text has an odd"
        " length of 3",
    )
    var upper = _query_params()
    upper.put("arg.0", ParamValue.of_bytes("00FF"))
    assert_equal(
        _error(sqlite_query_kind_id(), upper),
        "DATABASE_LOCATION_REFUSED: decode bytes: the character at position 2"
        " is not a lowercase hex digit",
    )


def test_a_kind_id_that_is_no_sqlite_kind_is_refused() raises:
    assert_equal(
        _error(UInt32(7), _table_params()),
        "DATABASE_LOCATION_REFUSED: decode: the kind id 7 is not a SQLite scan"
        " kind",
    )


def test_the_typed_builders_refuse_what_the_params_builder_refuses() raises:
    var refused = String("<no error>")
    try:
        _ = sqlite_table_binding("file:shop.db", "orders", Schema())
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "DATABASE_LOCATION_REFUSED: open sqlite:file:shop.db: a path that"
        " starts with 'file:' is a SQLite URI, which komira does not read",
    )
    var empty = String("<no error>")
    try:
        _ = sqlite_table_binding("/data/shop.db", "", Schema())
    except e:
        empty = String(e)
    assert_equal(
        empty,
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'table' is empty",
    )
    var odd_bytes = List[ParamValue]()
    odd_bytes.append(ParamValue.of_bytes("0"))
    var bad = String("<no error>")
    try:
        _ = sqlite_query_binding("/data/shop.db", "SELECT ?", odd_bytes, Schema())
    except e:
        bad = String(e)
    assert_equal(
        bad,
        "DATABASE_LOCATION_REFUSED: decode bytes: the hex text has an odd"
        " length of 1",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
