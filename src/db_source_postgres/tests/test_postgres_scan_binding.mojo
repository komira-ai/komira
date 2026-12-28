# The plan side of the two Postgres kinds: their ids and names, descriptors,
# the bindings the builders make (fingerprint over the params alone, names,
# canonical params, the learned schema, the credential's name), and every
# refusal of a param the kinds do not define, a param of the wrong type, a
# location komira will not connect to and an empty name. Each refusal is
# asserted by its full message. The last test holds the plan's side of the
# credential rule: an encoded binding carries the typed params and the
# credential's name, and no user, password or connection string.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema
from db_source import db_binding_fingerprint
from db_source_postgres import (
    POSTGRES_QUERY_KIND_NAME,
    POSTGRES_TABLE_KIND_NAME,
    postgres_binding_from_params,
    postgres_location,
    postgres_query_binding,
    postgres_query_descriptor,
    postgres_query_kind_id,
    postgres_table_binding,
    postgres_table_descriptor,
    postgres_table_kind_id,
)
from plan_wire import binding_to_bytes
from scan_source.pushdown_gate import GATE_OPS_COMPARISON, GATE_SHAPED
from scan_source.scan_binding import (
    SCAN_ORIENTATION_COLUMNAR,
    SNAPSHOT_NONE,
)
from scan_source.scan_params import ParamValue, ScanParams
from scan_source.source_variant import SOURCE_VARIANT_BINDING

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _QUERY_TEXT = "SELECT id FROM orders WHERE cents > 1000"


def _schema() -> Schema:
    return Schema.from_fields_2(
        Field("id", ArrowType.INT64, True), Field("region", ArrowType.STRING, True)
    )


def _server(mut p: ScanParams):
    p.put_str("host", "db.example.com")
    p.put_i64("port", 5432)
    p.put_str("database", "crm")
    p.put_str("tls", "verify-full")


def _table_params() -> ScanParams:
    var p = ScanParams()
    _server(p)
    p.put_str("schema", "public")
    p.put_str("table", "orders")
    return p^


def _query_params() -> ScanParams:
    var p = ScanParams()
    _server(p)
    p.put_str("query", _QUERY_TEXT)
    return p^


def _error(kind_id: UInt32, params: ScanParams) -> String:
    try:
        _ = postgres_binding_from_params(kind_id, params, Schema())
    except e:
        return String(e)
    return String("<no error>")


def _table_error(params: ScanParams) -> String:
    return _error(postgres_table_kind_id(), params)


def _query_error(params: ScanParams) -> String:
    return _error(postgres_query_kind_id(), params)


def _refused_table(reason: String) -> String:
    return (
        String("DATABASE_LOCATION_REFUSED: decode komira.postgres.table: ")
        + reason
    )


def _refused_query(reason: String) -> String:
    return (
        String("DATABASE_LOCATION_REFUSED: decode komira.postgres.query: ")
        + reason
    )


def test_kind_ids_and_names_are_the_wire_numbers() raises:
    assert_equal(POSTGRES_TABLE_KIND_NAME, "komira.postgres.table")
    assert_equal(POSTGRES_QUERY_KIND_NAME, "komira.postgres.query")
    assert_equal(postgres_table_kind_id(), UInt32(2748951071))
    assert_equal(postgres_query_kind_id(), UInt32(2501594659))
    assert_equal(postgres_table_descriptor().kind_id, UInt32(2748951071))
    assert_equal(postgres_query_descriptor().kind_id, UInt32(2501594659))
    assert_equal(postgres_table_descriptor().kind_name, "komira.postgres.table")
    assert_equal(postgres_query_descriptor().kind_name, "komira.postgres.query")


def test_descriptors_carry_the_gate_policy_and_required_params() raises:
    var t = postgres_table_descriptor()
    var q = postgres_query_descriptor()
    assert_equal(t.gate.mode, GATE_SHAPED)
    assert_equal(t.gate.allowed_binary_ops, GATE_OPS_COMPARISON)
    assert_true(t.gate.allow_and_recurse)
    assert_true(t.gate.allow_in_list)
    assert_false(t.gate.require_stat_friendly_col)
    assert_equal(t.orientation, SCAN_ORIENTATION_COLUMNAR)
    assert_equal(t.snapshot_policy, SNAPSHOT_NONE)
    assert_equal(q.orientation, SCAN_ORIENTATION_COLUMNAR)
    assert_equal(q.snapshot_policy, SNAPSHOT_NONE)
    var want_table: List[String] = [
        "host", "port", "database", "tls", "schema", "table"
    ]
    var want_query: List[String] = ["host", "port", "database", "tls", "query"]
    assert_equal(len(t.required_params), 6)
    assert_equal(len(q.required_params), 5)
    for i in range(6):
        assert_equal(t.required_params[i], want_table[i])
    for i in range(5):
        assert_equal(q.required_params[i], want_query[i])


def test_the_location_text_is_host_port_database() raises:
    assert_equal(
        postgres_location("db.example.com", 5432, "crm"),
        "postgres://db.example.com:5432/crm",
    )


def test_table_binding_has_its_fields_and_the_params_only_fingerprint() raises:
    var b = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "orders",
        _CRED, _schema(),
    )
    assert_equal(b.fingerprint, db_binding_fingerprint(
        "komira.postgres.table", _table_params()
    ))
    assert_equal(b.structural_id, b.fingerprint)
    assert_equal(b.kind_id, UInt32(2748951071))
    assert_equal(b.kind_name, "komira.postgres.table")
    assert_equal(b.name, "postgres://db.example.com:5432/crm table=public.orders")
    assert_equal(b.credential, _CRED)
    assert_equal(b.params.num_params(), 6)
    assert_equal(b.params.get_str("host"), "db.example.com")
    assert_equal(b.params.get_i64("port"), Int64(5432))
    assert_equal(b.params.get_str("database"), "crm")
    assert_equal(b.params.get_str("tls"), "verify-full")
    assert_equal(b.params.get_str("schema"), "public")
    assert_equal(b.params.get_str("table"), "orders")
    assert_equal(b.schema.num_columns(), 2)
    assert_equal(b.snapshot_policy, SNAPSHOT_NONE)
    assert_equal(b.snapshot_token, UInt64(0))
    assert_equal(b.orientation, SCAN_ORIENTATION_COLUMNAR)
    assert_equal(b.pushdown_gate.mode, GATE_SHAPED)


def test_the_fingerprints_equal_the_python_sdk_goldens() raises:
    """The SDK pins these two numbers for the same params
    (python/tests/plan/test_postgres_connection_string.py): a fold that
    drifts on either side breaks the pair here or there."""
    var table = postgres_table_binding(
        "db.example.com", 5432, "crm", "require", "public", "orders",
        _CRED, _schema(),
    )
    assert_equal(table.fingerprint, UInt64(18170455767840561102))
    var query = postgres_query_binding(
        "db.example.com", 5432, "crm", "require", "SELECT id FROM orders",
        _CRED, Schema(),
    )
    assert_equal(query.fingerprint, UInt64(11907660263214471446))


def test_query_binding_has_its_fields_and_the_params_only_fingerprint() raises:
    var b = postgres_query_binding(
        "db.example.com", 5432, "crm", "verify-full", _QUERY_TEXT, _CRED,
        Schema(),
    )
    assert_equal(b.fingerprint, db_binding_fingerprint(
        "komira.postgres.query", _query_params()
    ))
    assert_equal(b.kind_id, UInt32(2501594659))
    assert_equal(b.kind_name, "komira.postgres.query")
    assert_equal(b.name, "postgres://db.example.com:5432/crm query")
    assert_equal(b.credential, _CRED)
    assert_equal(b.params.num_params(), 5)
    assert_equal(b.params.get_str("query"), _QUERY_TEXT)
    assert_equal(b.schema.num_columns(), 0)


def test_the_binding_is_canonical_whatever_order_params_were_put_in() raises:
    var reversed = ScanParams()
    reversed.put_str("table", "orders")
    reversed.put_str("schema", "public")
    reversed.put_str("tls", "verify-full")
    reversed.put_str("database", "crm")
    reversed.put_i64("port", 5432)
    reversed.put_str("host", "db.example.com")
    var b = postgres_binding_from_params(
        postgres_table_kind_id(), reversed, Schema(), _CRED
    )
    var typed = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "orders",
        _CRED, Schema(),
    )
    assert_equal(b.fingerprint, typed.fingerprint)
    assert_equal(b.params.render(), typed.params.render())


def test_the_credential_is_not_in_the_fingerprint_and_is_in_the_identity() raises:
    var a = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "orders",
        "uri.aaaaaaaaaaaaaaaa", Schema(),
    )
    var b = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "orders",
        "uri.bbbbbbbbbbbbbbbb", Schema(),
    )
    var none = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "orders",
        "", Schema(),
    )
    assert_equal(a.fingerprint, b.fingerprint)
    assert_equal(a.fingerprint, none.fingerprint)
    assert_true(a.identity_hash() != b.identity_hash())
    assert_true(a.identity_hash() != none.identity_hash())
    assert_true(a.render().endswith(" credential=uri.aaaaaaaaaaaaaaaa"))
    assert_equal(none.credential, "")


def test_the_learned_schema_is_carried_and_not_part_of_the_fingerprint() raises:
    var empty = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "orders",
        _CRED, Schema(),
    )
    var learned = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "orders",
        _CRED, _schema(),
    )
    assert_equal(empty.schema.num_columns(), 0)
    assert_equal(learned.schema.num_columns(), 2)
    assert_equal(empty.fingerprint, learned.fingerprint)


def test_wire_has_no_connection_string_field() raises:
    """An encoded binding holds the typed params and the credential's name. A
    password, a user and a `postgresql://` string were never given to it, and
    no key of its params could carry one."""
    var b = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "orders",
        _CRED, _schema(),
    )
    var keys: List[String] = [
        "database", "host", "port", "schema", "table", "tls"
    ]
    assert_equal(b.params.num_params(), len(keys))
    for i in range(len(keys)):
        assert_equal(b.params.key_at(i), keys[i])
    var bytes = binding_to_bytes(b, SOURCE_VARIANT_BINDING)
    assert_true(_contains(bytes, _CRED))
    assert_true(_contains(bytes, "db.example.com"))
    assert_true(_contains(bytes, "verify-full"))
    var absent: List[String] = [
        "s3cret-marker", "pg_user_marker", "postgresql://", "password", "user"
    ]
    for i in range(len(absent)):
        assert_false(_contains(bytes, absent[i]), absent[i])


def _contains(bytes: List[UInt8], text: String) -> Bool:
    var t = text.as_bytes()
    if len(t) == 0 or len(bytes) < len(t):
        return False
    for start in range(len(bytes) - len(t) + 1):
        var same = True
        for i in range(len(t)):
            if bytes[start + i] != t[i]:
                same = False
                break
        if same:
            return True
    return False


def test_a_param_no_kind_defines_is_refused_by_name() raises:
    var p = _table_params()
    p.put_str("connection", "postgresql://u:p@db.example.com/db")
    assert_equal(
        _table_error(p),
        _refused_table("the param 'connection' is not defined by this kind"),
    )
    var q = _query_params()
    q.put_str("table", "orders")
    assert_equal(
        _query_error(q),
        _refused_query("the param 'table' is not defined by this kind"),
    )
    var t = _table_params()
    t.put_str("query", "SELECT 1")
    assert_equal(
        _table_error(t),
        _refused_table("the param 'query' is not defined by this kind"),
    )


def test_an_arg_param_is_refused_because_a_query_has_no_bound_values() raises:
    var p = _query_params()
    p.put_i64("arg.0", 1)
    assert_equal(
        _query_error(p),
        _refused_query("the param 'arg.0' is not defined by this kind"),
    )
    var t = _table_params()
    t.put_i64("arg.0", 1)
    assert_equal(
        _table_error(t),
        _refused_table("the param 'arg.0' is not defined by this kind"),
    )


def test_each_missing_param_is_refused_by_name() raises:
    var table_keys: List[String] = [
        "host", "port", "database", "tls", "schema", "table"
    ]
    for skip in range(len(table_keys)):
        var p = ScanParams()
        for i in range(len(table_keys)):
            if i == skip:
                continue
            var k = table_keys[i]
            if k == "port":
                p.put_i64(k, 5432)
            else:
                p.put_str(k, "x")
        assert_equal(
            _table_error(p),
            _refused_table("the param '" + table_keys[skip] + "' is missing"),
        )
    var q = ScanParams()
    _server(q)
    assert_equal(_query_error(q), _refused_query("the param 'query' is missing"))


def test_a_param_of_the_wrong_type_is_refused_by_name() raises:
    var p = _table_params()
    p.put_str("port", "5432")
    assert_equal(
        _table_error(p),
        _refused_table("the param 'port' must be an int64, not a string"),
    )
    var h = _table_params()
    h.put_i64("host", 7)
    assert_equal(
        _table_error(h),
        _refused_table("the param 'host' must be a string, not an int64"),
    )
    var t = _table_params()
    t.put_bool("tls", True)
    assert_equal(
        _table_error(t),
        _refused_table("the param 'tls' must be a string, not a bool"),
    )
    var d = _table_params()
    d.put_f64("database", 1.5)
    assert_equal(
        _table_error(d),
        _refused_table("the param 'database' must be a string, not a float64"),
    )
    var s = _table_params()
    s.put_u64("schema", 1)
    assert_equal(
        _table_error(s),
        _refused_table("the param 'schema' must be a string, not a uint64"),
    )
    var n = _table_params()
    n.put("table", ParamValue.of_bytes("00ff"))
    assert_equal(
        _table_error(n),
        _refused_table("the param 'table' must be a string, not bytes"),
    )
    var port = _table_params()
    port.put_u64("port", 5432)
    assert_equal(
        _table_error(port),
        _refused_table("the param 'port' must be an int64, not a uint64"),
    )
    var q = _query_params()
    q.put_i64("query", 1)
    assert_equal(
        _query_error(q),
        _refused_query("the param 'query' must be a string, not an int64"),
    )
    var f = _table_params()
    f.put_f64("port", 1.5)
    assert_equal(
        _table_error(f),
        _refused_table("the param 'port' must be an int64, not a float64"),
    )


def test_a_location_komira_will_not_connect_to_is_refused() raises:
    var host = _table_params()
    host.put_str("host", "u:p@db.example.com")
    assert_equal(
        _table_error(host),
        _refused_table(
            "the param 'host' holds '@', which komira refuses in a host"
        ),
    )
    var port = _table_params()
    port.put_i64("port", 0)
    assert_equal(
        _table_error(port),
        _refused_table("the param 'port' is 0, outside 1 to 65535"),
    )
    var high = _query_params()
    high.put_i64("port", 65536)
    assert_equal(
        _query_error(high),
        _refused_query("the param 'port' is 65536, outside 1 to 65535"),
    )
    var db = _query_params()
    db.put_str("database", "a/b")
    assert_equal(
        _query_error(db),
        _refused_query(
            "the param 'database' holds '/', which komira refuses in a"
            " database name"
        ),
    )
    var tls = _table_params()
    tls.put_str("tls", "disable")
    assert_equal(
        _table_error(tls),
        _refused_table("the param 'tls' is neither 'verify-full' nor 'require'"),
    )


def test_an_ipv6_host_that_starts_with_a_letter_is_decoded() raises:
    var hosts: List[String] = ["fd00::1", "fe80::1"]
    for host in hosts:
        var t = _table_params()
        t.put_str("host", host)
        assert_equal(_table_error(t), "<no error>")
        var q = _query_params()
        q.put_str("host", host)
        assert_equal(_query_error(q), "<no error>")


def test_an_empty_schema_table_or_query_is_refused() raises:
    var s = _table_params()
    s.put_str("schema", "")
    assert_equal(_table_error(s), _refused_table("the param 'schema' is empty"))
    var t = _table_params()
    t.put_str("table", "")
    assert_equal(_table_error(t), _refused_table("the param 'table' is empty"))
    var q = _query_params()
    q.put_str("query", "")
    assert_equal(_query_error(q), _refused_query("the param 'query' is empty"))


def test_a_kind_id_that_is_not_a_postgres_kind_is_refused() raises:
    assert_equal(
        _error(UInt32(238064540), _table_params()),
        "DATABASE_LOCATION_REFUSED: decode: the kind id 238064540 is not a"
        " Postgres scan kind",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
