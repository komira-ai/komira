"""The `sqlite:` connection string and the binding it becomes (komira/_db.py)
with no libkomira. Checked:

- every form of the string that is read gives the absolute path of the file:
  `sqlite:///<relative>` against the working directory, `sqlite:////<absolute>`,
  polars' `sqlite://<path>`, the scheme in any case, percent-escapes decoded as
  UTF-8 (a space, a non-ASCII letter, `#`, `?`);
- every string that is refused, by type, code, step and full message, and no
  message holds the string as written: another scheme (a server, a driver after
  `sqlite`, a scheme komira does not read), a string that is not a URL, a query
  parameter (named), a fragment, no path or an in-memory database, a path that
  starts with `file:`, a path holding `://` (`STORAGE_URL_REFUSED`), an escape
  that is not UTF-8, a NUL; another library's connection object is refused by
  the name of its type;
- the values of `params` and what each becomes in the binding, and every value
  that is refused by full message;
- the binding: the kind's id and name, the params sorted by key and typed on
  the wire, the pushdown gate, the snapshot policy, the layout, the variant;
  the fingerprint of a table read and of a query read with an argument of every
  type equal the values the engine computes of the same params, and the
  fingerprint does not depend on the order the params are given in;
- the plan holds typed fields only: two spellings of one path give the same
  binding byte for byte, and that binding is the one built from the typed
  fields alone; the string's spelling is in no byte of it;
- the probe plan that learns the columns: a LIMIT 0 over a scan of the binding
  with no columns, in a plan envelope of the current format version;
- the columns learned from the probe's Arrow schema, one field per column with
  the Arrow type the scan has (a large string is a string), and a column of a
  type the scan does not read refused by name;
- a frame over a binding with its learned columns: its columns and types, its
  scan key, its own column selection in the order given, and a plan that
  encodes with the binding as the scan's source.

    test_sqlite_connection_string.py
"""

import contextlib
import datetime
import decimal
import os
import pathlib
import sqlite3
import sys
import tempfile

from komira import _db, _ops
from komira._errors import UnsupportedOperation
from komira._plan import encode_plan
from komira._plan._rel import FORMAT_VERSION
from komira._plan._wire import arrow_id, field, pb, vocab

SPELLING = 'pass con="sqlite:///<path>"'
TABLE_GOLDEN = 10332199026015634786
QUERY_GOLDEN = 4212582437346799324
QUERY_TEXT = "SELECT id FROM orders WHERE cents > ? AND paid = ?"
QUERY_ARGS = [1000, True, 2.5, b"\x00\xff", "2026-12-01"]


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message, code=None, step=None):
    e = raised(call)
    assert type(e) is cls, repr(e)
    assert str(e) == message, str(e)
    assert (e.code, e.step) == (code, step), (e.code, e.step)
    return e


@contextlib.contextmanager
def working_directory():
    """A directory removed afterwards, made the working directory."""
    here = os.getcwd()
    with tempfile.TemporaryDirectory() as d:
        d = os.path.realpath(d)
        os.chdir(d)
        try:
            yield d
        finally:
            os.chdir(here)


def parse(con, reader="read_sql"):
    return _db.parse_sqlite_connection(con, reader)


def location(reason, reader="read_sql", code="DATABASE_LOCATION_REFUSED"):
    return f"{code}: {reader}(con=...) {reason}"


# --- the strings that are read ---------------------------------------------------


def test_every_form_of_the_string_gives_the_absolute_path_of_the_file():
    with working_directory() as d:
        absolute = os.path.join(d, "data", "shop.db")
        want = {
            "sqlite:///shop.db": os.path.join(d, "shop.db"),
            "sqlite:///sub/shop.db": os.path.join(d, "sub", "shop.db"),
            "sqlite:////data/shop.db": "/data/shop.db",
            "sqlite:///" + absolute: absolute,
            "sqlite://shop.db": os.path.join(d, "shop.db"),
            "sqlite://sub/shop.db": os.path.join(d, "sub", "shop.db"),
            "SQLITE:///shop.db": os.path.join(d, "shop.db"),
            "SQLite:////data/shop.db": "/data/shop.db",
            "sqlite:///my%20shop.db": os.path.join(d, "my shop.db"),
            "sqlite:///caf%C3%A9.db": os.path.join(d, "café.db"),
            "sqlite:///a%23b%3Fc.db": os.path.join(d, "a#b?c.db"),
            "sqlite:///%73hop.db": os.path.join(d, "shop.db"),
            "sqlite:///a/../shop.db": os.path.join(d, "shop.db"),
            "sqlite:///%2Fdata%2Fshop.db": "/data/shop.db",
        }
        for string, path in want.items():
            assert parse(string) == path, (string, parse(string))


def test_a_relative_path_is_resolved_against_the_working_directory_at_the_call():
    with working_directory() as first:
        before = parse("sqlite:///shop.db")
        with working_directory() as second:
            after = parse("sqlite:///shop.db")
    assert before == os.path.join(first, "shop.db"), before
    assert after == os.path.join(second, "shop.db"), after


# --- the strings that are refused ------------------------------------------------


def test_every_refusal_has_its_full_message_and_never_holds_the_string():
    cases = [
        ("postgresql://app:secret@db.example.com:5432/crm", location(f"is a postgresql URL, which komira does not read yet: {SPELLING}")),
        ("postgres://app:secret@db.example.com/crm", location(f"is a postgres URL, which komira does not read yet: {SPELLING}")),
        ("postgresql+psycopg://app:secret@db.example.com/crm", location(f"is a postgresql URL, which komira does not read yet: {SPELLING}")),
        ("mysql://app:secret@db.example.com/crm", location(f"is a mysql URL, which komira does not read yet: {SPELLING}")),
        ("mysql+pymysql://app:secret@db.example.com/crm", location(f"is a mysql URL, which komira does not read yet: {SPELLING}")),
        ("duckdb:///warehouse.duckdb", location(f"is a duckdb URL, which komira does not read: {SPELLING}")),
        ("host=db.example.com user=app password=secret", location(f"is not a URL: {SPELLING}")),
        ("/srv/data/shop.db", location(f"is not a URL: {SPELLING}")),
        ("sqlite:shop.db", location(f"is not a URL: {SPELLING}")),
        (
            "sqlite+pysqlite:///shop.db",
            location(f"names a driver after sqlite: komira reads through its own driver, so {SPELLING}"),
        ),
        (
            "sqlite:///shop.db?mode=ro",
            location("has the query parameter 'mode', which komira does not read on sqlite: remove it"),
        ),
        (
            "sqlite:///shop.db?%6Dode=ro&cache=shared",
            location("has the query parameter 'mode', which komira does not read on sqlite: remove it"),
        ),
        ("sqlite:///shop.db?", location("has a query string, which komira does not read on sqlite: remove it")),
        ("sqlite:///shop.db#orders", location("has a fragment: remove it, and write a '#' in the path as %23")),
        ("sqlite://", location(f"names no database file, and an in-memory database has none komira can open: {SPELLING}")),
        ("sqlite:///", location(f"names no database file, and an in-memory database has none komira can open: {SPELLING}")),
        (
            "sqlite:///:memory:",
            location(f"names no database file, and an in-memory database has none komira can open: {SPELLING}"),
        ),
        (
            "sqlite://:memory:",
            location(f"names no database file, and an in-memory database has none komira can open: {SPELLING}"),
        ),
        (
            "sqlite:///file:shop.db",
            location("has a path that starts with 'file:', a SQLite URI, which komira does not read"),
        ),
        (
            "sqlite:///%66ile:shop.db",
            location("has a path that starts with 'file:', a SQLite URI, which komira does not read"),
        ),
        ("sqlite:///shop%ff.db", location("has a percent-escape that is not valid UTF-8")),
        ("sqlite:///shop%00.db", location("has a path that holds a NUL character")),
    ]
    for string, message in cases:
        e = refuses(lambda: parse(string), UnsupportedOperation, message, "DATABASE_LOCATION_REFUSED", "bind")
        # The message never echoes the string; the fixed spelling it advises,
        # `sqlite:///<path>`, holds "sqlite://" itself, so it is read without it.
        assert string not in str(e).replace(SPELLING, ""), (string, str(e))
        assert e.status is None, e.status


def test_a_path_holding_a_url_is_a_storage_url_refusal():
    string = "sqlite:///s3://bucket/shop.db"
    message = location(
        "names a database file at a URL, and a SQLite file is read from a local path", code="STORAGE_URL_REFUSED"
    )
    e = refuses(lambda: parse(string), UnsupportedOperation, message, "STORAGE_URL_REFUSED", "bind")
    assert string not in str(e) and "bucket" not in str(e), str(e)


def test_the_reader_named_in_a_message_is_the_one_called():
    refuses(
        lambda: parse("sqlite://", "read_sql_table"),
        UnsupportedOperation,
        location(f"names no database file, and an in-memory database has none komira can open: {SPELLING}", "read_sql_table"),
        "DATABASE_LOCATION_REFUSED",
        "bind",
    )
    refuses(
        lambda: parse(sqlite3.connect(":memory:"), "read_sql_query"),
        UnsupportedOperation,
        f"read_sql_query(con=<sqlite3.Connection>) reads through komira's own driver: {SPELLING}",
    )


def test_a_connection_object_is_refused_naming_its_type():
    connection = sqlite3.connect(":memory:")
    try:
        refuses(
            lambda: parse(connection),
            UnsupportedOperation,
            f"read_sql(con=<sqlite3.Connection>) reads through komira's own driver: {SPELLING}",
        )
    finally:
        connection.close()
    refuses(lambda: parse(None), UnsupportedOperation, f"read_sql(con=<NoneType>) reads through komira's own driver: {SPELLING}")
    refuses(lambda: parse(5), UnsupportedOperation, f"read_sql(con=<int>) reads through komira's own driver: {SPELLING}")
    path = pathlib.Path("shop.db")
    name = f"{type(path).__module__}.{type(path).__qualname__}"
    refuses(
        lambda: parse(path),
        UnsupportedOperation,
        f"read_sql(con=<{name}>) reads through komira's own driver: {SPELLING}",
    )


# --- the values of params --------------------------------------------------------


def test_params_are_encoded_by_type():
    stamp = datetime.datetime(2026, 12, 1, 10, 30, 5)
    cases = [
        (1000, ("i64", 1000)),
        (-7, ("i64", -7)),
        (2**63 - 1, ("i64", 2**63 - 1)),
        (-(2**63), ("i64", -(2**63))),
        (True, ("bool", True)),
        (False, ("bool", False)),
        (2.5, ("f64", 2.5)),
        ("café", ("str", "café")),
        (b"\x00\xff\x10", ("bytes", "00ff10")),
        (bytearray(b"\xab"), ("bytes", "ab")),
        (b"", ("bytes", "")),
        (datetime.date(2026, 12, 1), ("str", "2026-12-01")),
        (stamp, ("str", "2026-12-01 10:30:05")),
        (stamp.replace(microsecond=250), ("str", "2026-12-01 10:30:05.000250")),
    ]
    for value, want in cases:
        assert _db.bind_args([value], "read_sql") == [want], value
        assert _db.bind_args((value,), "read_sql") == [want], value
    assert _db.bind_args(None, "read_sql") == []
    assert _db.bind_args([], "read_sql") == []
    got = _db.bind_args(QUERY_ARGS, "read_sql_query")
    assert got == [("i64", 1000), ("bool", True), ("f64", 2.5), ("bytes", "00ff"), ("str", "2026-12-01")], got


def test_a_value_params_cannot_bind_is_refused_by_full_message():
    aware = datetime.datetime(2026, 12, 1, tzinfo=datetime.timezone.utc)
    cases = [
        (
            "read_sql",
            {"a": 1},
            "read_sql(params=<dict>) is not read: pass a list or tuple of values for SQLite's ? placeholders",
        ),
        (
            "read_sql_query",
            "abc",
            "read_sql_query(params=<str>) is not read: pass a list or tuple of values for SQLite's ? placeholders",
        ),
        (
            "read_sql",
            [1, None],
            "read_sql(params[1]=None) is refused: SQLite binds no NULL through params, so write NULL in the query text",
        ),
        (
            "read_sql",
            [2**63],
            "read_sql(params[0]) is an int outside the range of a 64-bit integer, which SQLite binds: "
            "pass the value as text and cast it in the query",
        ),
        (
            "read_sql_query",
            [1, -(2**63) - 1],
            "read_sql_query(params[1]) is an int outside the range of a 64-bit integer, which SQLite binds: "
            "pass the value as text and cast it in the query",
        ),
        (
            "read_sql",
            [1, 2, aware],
            "read_sql(params[2]) is a datetime with a time zone, which SQLite has no type for: "
            "convert it to the zone you mean and pass it with tzinfo=None",
        ),
        (
            "read_sql",
            [decimal.Decimal("1.5")],
            "read_sql(params[0]=<decimal.Decimal>) is not a type SQLite binds: pass an int, float, str, bool, "
            "bytes, datetime.date or naive datetime.datetime",
        ),
        (
            "read_sql",
            [[1]],
            "read_sql(params[0]=<list>) is not a type SQLite binds: pass an int, float, str, bool, "
            "bytes, datetime.date or naive datetime.datetime",
        ),
    ]
    for reader, params, message in cases:
        refuses(lambda: _db.bind_args(params, reader), UnsupportedOperation, message)
    e = raised(lambda: _db.bind_args(["a\ud800"], "read_sql"))
    assert type(e) is ValueError and str(e) == "read_sql(params[0]) is not valid UTF-8", repr(e)


# --- the binding -----------------------------------------------------------------


def fields_of(*columns):
    return [field(name, arrow_id(arrow), nullable) for name, arrow, nullable in columns]


def wire_params(binding):
    return [(p.key, p.tag, p.s, p.i, p.f) for p in binding.params]


def test_the_table_binding_holds_the_typed_fields_of_the_read():
    columns = fields_of(("id", "int64", True), ("name", "string", True))
    binding = _db.table_binding("/data/shop.db", "orders", columns)
    assert binding.kind_id == 238064540, binding.kind_id
    assert binding.kind_name == "komira.sqlite.table"
    assert binding.name == "sqlite:/data/shop.db table=orders"
    assert wire_params(binding) == [
        ("path", vocab.PARAM_STR, "/data/shop.db", 0, 0.0),
        ("table", vocab.PARAM_STR, "orders", 0, 0.0),
    ]
    assert binding.fingerprint == TABLE_GOLDEN and binding.structural_id == TABLE_GOLDEN
    assert list(binding.schema.fields) == columns
    gate = binding.pushdown_gate
    assert gate.mode == vocab.GATE_SHAPED
    assert gate.allowed_binary_ops == 0b111111, gate.allowed_binary_ops
    assert gate.allow_and_recurse and gate.allow_in_list and not gate.require_stat_friendly_col
    assert binding.snapshot_policy == vocab.SNAPSHOT_NONE and binding.snapshot_token == 0
    assert binding.orientation == vocab.SOURCE_KIND_COLUMNAR
    assert binding.variant_tag == vocab.SOURCE_VARIANT_BINDING
    assert not binding.has_legacy_source_type and not binding.has_stats
    assert list(binding.pushdown_extra_cols) == []


def test_the_kind_ids_are_the_fnv_hashes_of_the_kind_names():
    assert _db.kind_id("komira.sqlite.table") == 238064540
    assert _db.kind_id("komira.sqlite.query") == 1131527260
    assert _db.TABLE_KIND_NAME == "komira.sqlite.table" and _db.QUERY_KIND_NAME == "komira.sqlite.query"


def test_the_query_binding_types_every_argument_and_sorts_the_params():
    args = _db.bind_args(QUERY_ARGS, "read_sql_query")
    binding = _db.query_binding("/data/shop.db", QUERY_TEXT, args)
    assert binding.kind_id == 1131527260 and binding.kind_name == "komira.sqlite.query"
    assert binding.name == "sqlite:/data/shop.db query"
    assert wire_params(binding) == [
        ("arg.0", vocab.PARAM_I64, "", 1000, 0.0),
        ("arg.1", vocab.PARAM_BOOL, "", 1, 0.0),
        ("arg.2", vocab.PARAM_F64, "", 0, 2.5),
        ("arg.3", vocab.PARAM_BYTES, "00ff", 0, 0.0),
        ("arg.4", vocab.PARAM_STR, "2026-12-01", 0, 0.0),
        ("path", vocab.PARAM_STR, "/data/shop.db", 0, 0.0),
        ("query", vocab.PARAM_STR, QUERY_TEXT, 0, 0.0),
    ]
    assert binding.fingerprint == QUERY_GOLDEN and binding.structural_id == QUERY_GOLDEN
    assert binding.variant_tag == vocab.SOURCE_VARIANT_BINDING


def test_the_params_of_eleven_arguments_are_sorted_as_text():
    binding = _db.query_binding("/d.db", "SELECT ?", _db.bind_args(list(range(11)), "read_sql"))
    keys = [p.key for p in binding.params]
    assert keys == [
        "arg.0", "arg.1", "arg.10", "arg.2", "arg.3", "arg.4", "arg.5", "arg.6", "arg.7", "arg.8", "arg.9",
        "path", "query",
    ], keys
    ints = {p.key: p.i for p in binding.params if p.key.startswith("arg.")}
    assert ints["arg.10"] == 10 and ints["arg.2"] == 2, ints


def test_the_fingerprint_depends_on_the_values_and_their_types_not_on_the_order_given():
    one = {"path": ("str", "/d.db"), "table": ("str", "t")}
    other = {"table": ("str", "t"), "path": ("str", "/d.db")}
    assert _db.fingerprint("komira.sqlite.table", one) == _db.fingerprint("komira.sqlite.table", other) == _db.fingerprint(
        "komira.sqlite.table", dict(sorted(one.items()))
    )
    assert _db.fingerprint("komira.sqlite.table", one) != _db.fingerprint("komira.sqlite.query", one)
    int_one = {"path": ("str", "/d.db"), "arg.0": ("i64", 1)}
    bool_one = {"path": ("str", "/d.db"), "arg.0": ("bool", True)}
    text_one = {"path": ("str", "/d.db"), "arg.0": ("str", "1")}
    prints = {_db.fingerprint("komira.sqlite.query", p) for p in (int_one, bool_one, text_one)}
    assert len(prints) == 3, prints
    negative = {"path": ("str", "/d.db"), "arg.0": ("i64", -1)}
    assert _db.fingerprint("komira.sqlite.query", negative) not in prints
    nan = {"path": ("str", "/d.db"), "arg.0": ("f64", float("nan"))}
    assert _db.fingerprint("komira.sqlite.query", nan) == _db.fingerprint("komira.sqlite.query", nan)
    assert _db.table_binding("/data/shop.db", "orders").fingerprint == TABLE_GOLDEN
    assert _db.table_binding("/data/shop.db", "Orders").fingerprint != TABLE_GOLDEN


def test_a_text_that_is_not_utf8_is_not_put_in_a_binding():
    e = raised(lambda: _db.table_binding("/d.db", "a\ud800"))
    assert type(e) is ValueError and str(e) == "table is not valid UTF-8", repr(e)
    e = raised(lambda: _db.query_binding("/d\ud800.db", "SELECT 1"))
    assert type(e) is ValueError and str(e) == "path is not valid UTF-8", repr(e)
    e = raised(lambda: _db.query_binding("/d.db", "SELECT '\ud800'"))
    assert type(e) is ValueError and str(e) == "query is not valid UTF-8", repr(e)


def typed_table_binding_of(path, table):
    """The binding of a table read written out from its typed fields alone."""
    return pb.WireScanBinding(
        kind_id=238064540,
        kind_name="komira.sqlite.table",
        name=f"sqlite:{path} table={table}",
        params=[
            pb.WireParam(key="path", tag=vocab.PARAM_STR, s=path),
            pb.WireParam(key="table", tag=vocab.PARAM_STR, s=table),
        ],
        schema=pb.WireSchema(),
        fingerprint=TABLE_GOLDEN,
        structural_id=TABLE_GOLDEN,
        pushdown_gate=pb.WirePushdownGate(
            mode=vocab.GATE_SHAPED, allowed_binary_ops=63, allow_and_recurse=True, allow_in_list=True
        ),
        snapshot_policy=vocab.SNAPSHOT_NONE,
        orientation=vocab.SOURCE_KIND_COLUMNAR,
        variant_tag=vocab.SOURCE_VARIANT_BINDING,
    )


def test_uri_plan_has_only_typed_fields():
    spellings = [
        "sqlite:////data/shop.db",
        "SQLITE:////data/shop.db",
        "sqlite:///%2Fdata%2Fshop.db",
        "sqlite:///%2fdata/%73hop.db",
        "sqlite:////data/../data/shop.db",
    ]
    golden = typed_table_binding_of("/data/shop.db", "orders")
    wire = []
    for string in spellings:
        binding = _db.table_binding(parse(string), "orders")
        assert binding == golden, string
        wire.append(binding.SerializeToString(deterministic=True))
        for spelling in ("sqlite:", "SQLITE", "%2", "%7", "..", "://"):
            assert spelling.encode() not in wire[-1].replace(b"sqlite:/data/shop.db", b""), (string, spelling)
    assert len(set(wire)) == 1, "the spellings of one path gave different bytes"
    assert wire[0] == golden.SerializeToString(deterministic=True)
    assert {f.name for f, _ in binding.ListFields()} == {
        "kind_id",
        "kind_name",
        "name",
        "params",
        "schema",
        "fingerprint",
        "structural_id",
        "pushdown_gate",
        "snapshot_policy",
        "orientation",
        "variant_tag",
    }


def test_two_spellings_of_a_relative_path_give_the_same_binding():
    with working_directory():
        spellings = ["sqlite:///shop.db", "sqlite://shop.db", "sqlite:///%73hop.db", "sqlite:///./shop.db"]
        bindings = [_db.table_binding(parse(s), "orders").SerializeToString(deterministic=True) for s in spellings]
        assert len(set(bindings)) == 1, "the spellings of one path gave different bytes"
        spelled = [_db.query_binding(parse(s), "SELECT 1").SerializeToString(deterministic=True) for s in spellings]
        assert len(set(spelled)) == 1, "the spellings of one path gave different query bytes"


# --- the probe -------------------------------------------------------------------


def test_the_probe_is_a_limit_of_zero_over_a_scan_with_no_columns():
    binding = _db.table_binding("/data/shop.db", "orders")
    envelope = _db.probe_envelope(binding)
    assert envelope.format_version == FORMAT_VERSION, envelope.format_version
    plan = envelope.plan
    assert plan.WhichOneof("node") == "limit"
    assert (plan.limit.n, plan.limit.offset) == (0, 0)
    assert list(plan.output_schema.fields) == []
    child = plan.limit.child
    assert child.WhichOneof("node") == "scan"
    assert list(child.output_schema.fields) == []
    assert child.scan.has_schema and list(child.scan.schema.fields) == []
    assert child.scan.source_kind == vocab.SOURCE_KIND_COLUMNAR
    assert not child.scan.has_projection and not child.scan.has_filter and not child.scan.has_row_count
    assert child.scan.source.WhichOneof("payload") == "binding"
    assert child.scan.source.binding == binding
    assert list(child.scan.source.binding.schema.fields) == []
    assert not envelope.HasField("write_target")
    assert pb.WirePlanEnvelope.FromString(envelope.SerializeToString()) == envelope


def test_the_probe_of_a_query_carries_its_arguments():
    args = _db.bind_args(QUERY_ARGS, "read_sql")
    binding = _db.query_binding("/data/shop.db", QUERY_TEXT, args)
    got = _db.probe_envelope(binding).plan.limit.child.scan.source.binding
    assert got.kind_name == "komira.sqlite.query" and got.fingerprint == QUERY_GOLDEN
    assert [p.key for p in got.params] == ["arg.0", "arg.1", "arg.2", "arg.3", "arg.4", "path", "query"]


# --- the columns learned from the probe ------------------------------------------


class Type:
    """What pyarrow's `str(type)` says of a type."""

    def __init__(self, text):
        self.text = text

    def __str__(self):
        return self.text


class Column:
    def __init__(self, name, text, nullable=True):
        self.name, self.type, self.nullable = name, Type(text), nullable


def test_each_arrow_type_of_the_probe_is_the_scans_field():
    cases = [
        ("int64", "int64"),
        ("double", "float64"),
        ("string", "string"),
        ("large_string", "string"),
        ("string_view", "string"),
        ("binary", "binary"),
        ("large_binary", "binary"),
        ("binary_view", "binary"),
        ("date32[day]", "date32"),
        ("timestamp[us]", "timestamp_us"),
        ("timestamp[ms]", "timestamp_ms"),
        ("timestamp[ns]", "timestamp_ns"),
        ("timestamp[s]", "timestamp_s"),
        ("bool", "bool"),
        ("int8", "int8"),
        ("int16", "int16"),
        ("int32", "int32"),
        ("uint8", "uint8"),
        ("uint16", "uint16"),
        ("uint32", "uint32"),
        ("uint64", "uint64"),
        ("halffloat", "float16"),
        ("float", "float32"),
    ]
    columns = [Column(f"c{i}", text, nullable=i % 2 == 0) for i, (text, _) in enumerate(cases)]
    got = _db.learned_fields(columns)
    want = [field(f"c{i}", arrow_id(arrow), i % 2 == 0) for i, (_, arrow) in enumerate(cases)]
    assert got == want
    assert _db.learned_fields([]) == []
    # komira's Arrow export of SQLite's types.
    shop = _db.learned_fields(
        [Column("id", "int64"), Column("name", "string"), Column("blob", "binary"), Column("price", "double")]
    )
    assert [(f.name, f.arrow_type_id) for f in shop] == [
        ("id", arrow_id("int64")),
        ("name", arrow_id("string")),
        ("blob", arrow_id("binary")),
        ("price", arrow_id("float64")),
    ]


def test_a_column_of_a_type_the_scan_does_not_read_is_refused_by_name():
    refuses(
        lambda: _db.learned_fields([Column("id", "int64"), Column("amount", "decimal128(10, 2)")]),
        UnsupportedOperation,
        "the database answered the column 'amount' as Arrow type decimal128(10, 2), "
        "which a scan of a database does not read: cast it in the query",
    )


# --- a frame over the binding ----------------------------------------------------


class Stub:
    """A session that records what the plan door is given."""

    def __init__(self):
        self.calls = []

    def _plan_stream(self, plan):
        self.calls.append(plan)
        return "result"


def frame_of(columns=None):
    learned = fields_of(("id", "int64", True), ("name", "string", True), ("total", "float64", True))
    binding = _db.table_binding("/data/shop.db", "orders", learned)
    session = Stub()
    return session, binding, _db._frame(session, binding, columns)


def test_a_frame_over_the_binding_has_the_learned_columns_and_a_scan_key_of_its_identity():
    session, binding, df = frame_of()
    assert df.columns == ["id", "name", "total"]
    assert df.dtypes == {"id": "int64", "name": "string", "total": "float64"}
    key = "sqlite:/data/shop.db table=orders#" + "%016x" % TABLE_GOLDEN
    assert df._plan == _ops.scan(key, "database", (_ops.Field("id", "int64"), _ops.Field("name", "string"), _ops.Field("total", "float64")))
    assert list(df._sources) == [key]
    assert df._session is session
    encoded = encode_plan(df._plan, df._sources)
    scan = encoded.plan.scan
    assert scan.source.WhichOneof("payload") == "binding"
    assert scan.source.binding == binding
    assert scan.has_schema and scan.source_kind == vocab.SOURCE_KIND_COLUMNAR
    assert [f.name for f in encoded.plan.output_schema.fields] == ["id", "name", "total"]


def test_the_columns_of_a_table_read_are_the_frames_own_selection_in_the_order_given():
    _, _, df = frame_of(["total", "id"])
    assert df.columns == ["total", "id"]
    assert df._plan.__class__.__name__ == "Project"
    assert [f.name for f in encode_plan(df._plan, df._sources).plan.output_schema.fields] == ["total", "id"]


def test_two_reads_of_one_table_under_different_names_have_different_scan_keys():
    learned = fields_of(("id", "int64", True))
    one = _db.table_binding("/data/shop.db", "orders", learned)
    two = _db.table_binding("/data/shop.db", "Orders", learned)
    a = _db._frame(Stub(), one, None)
    b = _db._frame(Stub(), two, None)
    assert list(a._sources) != list(b._sources)


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("sqlite connection string: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
