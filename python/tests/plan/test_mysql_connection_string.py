"""The `mysql:` connection string, the login it becomes and the binding it
builds (komira/_db.py) with no libkomira. Checked:

- every spelling of the string that is read gives its host, port, database,
  user, password and TLS mode: `mysql` and `mysql+<driver>` in any case, the
  port 3306 when absent, the TLS mode always `verify-full`, percent-escapes
  decoded as UTF-8 in the user, password, host and database, an IPv6 host in
  brackets (also one that starts with a hex letter, `fd00::1`, which the
  binding carries as written and the location writes in brackets);
- every string that is refused, by type, code, step and full message, and no
  message holds the string, the user or the password: no user, no password
  (`CREDENTIAL_UNBOUND`), no database, a path of more than one segment, no
  host, a bad port, a Unix-domain socket host, a host or database shaped like
  a connection string, any query parameter (named by its position, never by its
  text), a fragment, an escape that is not UTF-8, a NUL, a login that is too
  long;
- the credential's name: `uri.` and the first 16 hex digits of the SHA-256 of
  `mysql://<user>@<host>:<port>/<database>`, against digests worked out by
  hand, the same for every spelling of the scheme, and different for another
  user, host, port or database;
- the binding: the kinds' ids and names, the params typed and sorted by key,
  the fingerprint of the params fold against the numbers the Mojo scan kinds
  assert, and an `access` holding the credential's name and nothing else;
- `test_uri_plan_has_only_typed_fields`: the plan holds typed fields only, the
  same bytes for every spelling and for any password, and the password, the
  user and the string are in no byte of the binding, the probe, the frame's
  plan, their text, or a repr;
- the fields the probe's Arrow schema becomes: a DECIMAL and a TIMESTAMP WITH
  TIME ZONE are the bytes of the engine's `Field.decimal128` and
  `Field.timestamp`;
- the readers on a session that records its calls: the password credential is
  sealed before the probe, a refusal seals nothing, `read_sql` tries the table
  and then the query, `params`, `schema` and `partition_on` are refused by
  full message before any connection, `coerce_float` casts a DECIMAL column to
  float64 in the pandas readers and the polars readers keep it.

    test_mysql_connection_string.py
"""

import sys

from google.protobuf import text_format

import komira
import komira.pl as kpl
from komira import _db
from komira._errors import CredentialsError, KomiraError, UnsupportedOperation
from komira._plan import encode_plan
from komira._plan._rel import ACCESS_FORMAT_VERSION
from komira._plan._wire import DICT_INDEX_INT32, arrow_id, field, pb, vocab
from komira._session import Session
from komira.plan.v1 import bound_source_pb2

SPELLING = 'pass con="mysql://<user>:<password>@<host>[:<port>]/<database>"'
USER = "uzr_marker"
PASSWORD = "pw_marker_8f3a"
BASE = f"mysql://{USER}:{PASSWORD}@db.example.com:3306/crm"
TABLE_KIND_ID = 380568586
QUERY_KIND_ID = 4052395834
TABLE_GOLDEN = 819521207836096134
QUERY_GOLDEN = 9485838128930091047
QUERY_TEXT = "SELECT id FROM orders"
# SHA-256 of `mysql://app@db.example.com:3306/crm`, first 16 hex digits.
APP_NAME = "uri.c98d97dc8b13a8b6"
# SHA-256 of the login text of user `ann smith` on host `::1`, port 6543, database `my_db`.
ANN_NAME = "uri.ae8c40942b0dfb55"
# SHA-256 of `mysql://p@q@db.example.com:3306/crm`.
AT_NAME = "uri.89d294354cbfe4a8"

APP_NAME_OF_MARKER = _db.parse_mysql_connection(BASE, "read_sql").credential_name()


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


def parse(con, reader="read_sql", arg="con"):
    return _db.parse_mysql_connection(con, reader, arg)


def fields_of(parsed):
    return (parsed.host, parsed.port, parsed.database, parsed.user, parsed.password, parsed.tls)


def location(reason, reader="read_sql", arg="con"):
    return f"DATABASE_LOCATION_REFUSED: {reader}({arg}=...) {reason}"


# --- the strings that are read ---------------------------------------------------


def test_every_spelling_of_the_string_gives_its_parsed_fields():
    full = "verify-full"
    want = {
        "mysql://app:pw@db.example.com:3306/crm": ("db.example.com", 3306, "crm", "app", "pw", full),
        "mysql://app:pw@db.example.com/crm": ("db.example.com", 3306, "crm", "app", "pw", full),
        "mysql://app:pw@db.example.com:6543/crm": ("db.example.com", 6543, "crm", "app", "pw", full),
        "mysql+pymysql://app:pw@db.example.com/crm": ("db.example.com", 3306, "crm", "app", "pw", full),
        "mysql+mysqldb://app:pw@db.example.com/crm": ("db.example.com", 3306, "crm", "app", "pw", full),
        "MYSQL://app:pw@db.example.com/crm": ("db.example.com", 3306, "crm", "app", "pw", full),
        "MySQL+PyMySQL://app:pw@db.example.com/crm": ("db.example.com", 3306, "crm", "app", "pw", full),
        "mysql://app:pw@127.0.0.1:53306/crm": ("127.0.0.1", 53306, "crm", "app", "pw", full),
        "mysql://app:pw@[::1]:6543/crm": ("::1", 6543, "crm", "app", "pw", full),
        "mysql://app:pw@[::1]/crm": ("::1", 3306, "crm", "app", "pw", full),
        "mysql://ann%20smith:p%40ss%2F%3A%23@[::1]:6543/my%5Fdb": ("::1", 6543, "my_db", "ann smith", "p@ss/:#", full),
        "mysql://app:pw@[fd00::1]/crm": ("fd00::1", 3306, "crm", "app", "pw", full),
        "mysql://app:pw@[fe80::1]:6543/crm": ("fe80::1", 6543, "crm", "app", "pw", full),
        "mysql://app:caf%C3%A9@db.example.com/d%C3%A9": ("db.example.com", 3306, "dé", "app", "café", full),
        "mysql://app:a:b@db.example.com/crm": ("db.example.com", 3306, "crm", "app", "a:b", full),
        "mysql://p:a@b@db.example.com/crm": ("db.example.com", 3306, "crm", "p", "a@b", full),
        "mysql://app:pw@d%62.example.com/crm": ("db.example.com", 3306, "crm", "app", "pw", full),
        "mysql://app:pw@db.example.com:65535/crm": ("db.example.com", 65535, "crm", "app", "pw", full),
        "mysql://app:pw@db.example.com:1/crm": ("db.example.com", 1, "crm", "app", "pw", full),
    }
    for string, fields in want.items():
        assert fields_of(parse(string)) == fields, string


def test_names_mysql_tells_the_spellings_of_the_scheme_from_every_other_value():
    for string in ("mysql://db.example.com/d", "mysql+pymysql://db.example.com/d", "MYSQL://db.example.com/d", "Mysql+x://db.example.com/d"):
        assert _db.names_mysql(string), string
    for value in ("sqlite:///a.db", "postgresql://db.example.com/d", "mysqlx://db.example.com/d", "mysql+://db.example.com/d", "mysql:h/d", "", None, 5, b"mysql://db.example.com/d"):
        assert not _db.names_mysql(value), repr(value)


def test_the_connection_shows_its_location_and_never_its_user_or_password():
    conn = parse(BASE)
    assert conn.location() == "mysql://db.example.com:3306/crm"
    shown = repr(conn)
    assert shown == "MysqlConnection(host='db.example.com', port=3306, database='crm', tls='verify-full')", shown
    assert USER not in shown and PASSWORD not in shown
    assert parse("mysql://app:pw@[::1]:3306/shop").location() == "mysql://[::1]:3306/shop"
    assert parse("mysql://app:pw@[::1]/shop").location() == "mysql://[::1]:3306/shop"


# --- the credential's name -------------------------------------------------------


def test_the_credential_name_is_the_digest_of_the_login_and_the_location():
    assert parse("mysql://app:pw@db.example.com:3306/crm").credential_name() == APP_NAME
    assert parse("mysql://ann%20smith:pw@[::1]:6543/my%5Fdb").credential_name() == ANN_NAME
    assert parse("mysql://p%40q:pw@db.example.com/crm").credential_name() == AT_NAME


def test_the_credential_name_does_not_depend_on_the_password_or_the_scheme():
    names = {
        parse(s).credential_name()
        for s in (
            "mysql://app:one@db.example.com/crm",
            "mysql://app:two@db.example.com:3306/crm",
            "mysql+pymysql://app:one@db.example.com/crm",
            "MYSQL://app:one@db.example.com/crm",
        )
    }
    assert names == {APP_NAME}, names


def test_the_credential_name_changes_with_the_user_the_host_the_port_and_the_database():
    names = [
        parse(s).credential_name()
        for s in (
            "mysql://app:pw@db.example.com/crm",
            "mysql://other:pw@db.example.com/crm",
            "mysql://app:pw@other.example.com/crm",
            "mysql://app:pw@db.example.com:6543/crm",
            "mysql://app:pw@db.example.com/other",
        )
    ]
    assert len(set(names)) == 5, names
    for name in names:
        assert name.startswith("uri.") and len(name) == 20 and set(name[4:]) <= set("0123456789abcdef"), name


def test_the_credential_name_of_a_mysql_login_is_not_the_name_of_the_same_postgres_login():
    mysql = parse("mysql://app:pw@db.example.com:3306/crm").credential_name()
    postgres = _db.parse_postgres_connection("postgresql://app:pw@db.example.com:3306/crm", "read_sql").credential_name()
    assert mysql != postgres


# --- the strings that are refused ------------------------------------------------


def test_every_refusal_has_its_full_message_and_never_holds_the_string_the_user_or_the_password():
    base = f"{USER}:{PASSWORD}@db.example.com"
    unbound = (
        CredentialsError,
        "CREDENTIAL_UNBOUND: read_sql(con=...) has no password, which komira reads from the URL alone "
        f"(no option file, no environment): {SPELLING}",
        "CREDENTIAL_UNBOUND",
    )

    def refused(reason):
        return (UnsupportedOperation, location(reason), "DATABASE_LOCATION_REFUSED")

    shaped_host = "has a host that holds one of @ / ? # = a space or a control character"
    shaped_database = "has a database name that holds one of @ / ? # = a space or a control character"

    def unknown(position):
        return refused(f"has a query parameter at position {position}, which komira does not read on mysql: remove it")

    empty = refused("has an empty query parameter: remove it")
    fragment = refused("has a fragment: remove it, and write a '#' in the password as %23")
    cases = [
        (f"mysql://{USER}@db.example.com/crm", unbound),
        (f"mysql://{USER}:@db.example.com/crm", unbound),
        (f"mysql://{USER}:@db.example.com/crm?ssl-mode=required", unknown(1)),
        ("mysql://db.example.com/crm", refused(f"has no user: {SPELLING}")),
        (f"mysql://:{PASSWORD}@db.example.com/crm", refused(f"has no user: {SPELLING}")),
        ("mysql://@db.example.com/crm", refused(f"has no user: {SPELLING}")),
        (f"mysql://{base}", refused(f"names no database: {SPELLING}")),
        (f"mysql://{base}/", refused(f"names no database: {SPELLING}")),
        (f"mysql://{base}/crm/other", refused("has more than one segment after the host: the database name is the only one")),
        (f"mysql://{USER}:{PASSWORD}@/crm", refused(f"has no host: {SPELLING}")),
        (f"mysql://{USER}:{PASSWORD}@:3306/crm", refused(f"has no host: {SPELLING}")),
        (
            f"mysql://{USER}:{PASSWORD}@%2Fvar%2Frun%2Fmysqld%2Fmysqld.sock/crm",
            refused("has a Unix-domain socket as its host, which komira does not read: name a host and a port"),
        ),
        (f"mysql://{USER}:{PASSWORD}@h%40x/crm", refused(shaped_host)),
        (f"mysql://{USER}:{PASSWORD}@h%3Dx/crm", refused(shaped_host)),
        (f"mysql://{USER}:{PASSWORD}@h%3Fx/crm", refused(shaped_host)),
        (f"mysql://{USER}:{PASSWORD}@h%23x/crm", refused(shaped_host)),
        (f"mysql://{USER}:{PASSWORD}@h%20x/crm", refused(shaped_host)),
        (f"mysql://{USER}:{PASSWORD}@h%00x/crm", refused(shaped_host)),
        (f"mysql://{USER}:{PASSWORD}@a%2Fb/crm", refused(shaped_host)),
        (
            f"mysql://{USER}:{PASSWORD}@::1/crm",
            refused("has a host with a ':' outside brackets: write an IPv6 address as [::1]"),
        ),
        (
            f"mysql://{USER}:{PASSWORD}@[::1/crm",
            refused(f"has a host that opens a '[' and does not close it before the port: {SPELLING}"),
        ),
        (
            f"mysql://{USER}:{PASSWORD}@[::1]x/crm",
            refused(f"has a host that opens a '[' and does not close it before the port: {SPELLING}"),
        ),
        (f"mysql://{base}/my%2Fdb", refused(shaped_database)),
        (f"mysql://{base}/d%3Fb", refused(shaped_database)),
        (f"mysql://{base}/d%40b", refused(shaped_database)),
        (f"mysql://{base}/d%3Db", refused(shaped_database)),
        (f"mysql://{base}/d%23b", refused(shaped_database)),
        (f"mysql://{base}/my%20db", refused(shaped_database)),
        (f"mysql://{base}/crm?ssl-mode=required", unknown(1)),
        (f"mysql://{base}/crm?charset=utf8mb4", unknown(1)),
        (f"mysql://{base}/crm?sslmode=require", unknown(1)),
        (f"mysql://{base}/crm?user=other&password=hunter2", unknown(1)),
        (f"mysql://{base}/crm?charset=utf8mb4&host=elsewhere", unknown(1)),
        (f"mysql://{base}/crm?hunter2", unknown(1)),
        (f"mysql://{base}/crm?hunter2&x=1", unknown(1)),
        (f"mysql://{base}/crm?", empty),
        (f"mysql://{base}/crm?&charset=utf8", empty),
        (f"mysql://{base}/crm?=utf8", empty),
        (f"mysql://{base}/crm#frag", fragment),
        (f"mysql://{USER}:pw%23x@db.example.com/crm#", fragment),
        (f"mysql://{USER}:{PASSWORD}%FF@db.example.com/crm", refused("has a percent-escape that is not valid UTF-8")),
        (f"mysql://{USER}%FF:{PASSWORD}@db.example.com/crm", refused("has a percent-escape that is not valid UTF-8")),
        (f"mysql://{USER}:{PASSWORD}%00@db.example.com/crm", refused("has a user or password that holds a NUL character")),
        (f"mysql://{USER}%00:{PASSWORD}@db.example.com/crm", refused("has a user or password that holds a NUL character")),
        (f"mysql://{USER}:{'a' * 4097}@db.example.com/crm", refused("has a user or password longer than 4096 bytes of UTF-8")),
        (f"mysql://{'u' * 4097}:{PASSWORD}@db.example.com/crm", refused("has a user or password longer than 4096 bytes of UTF-8")),
        (f"mysql://{USER}:{'é' * 2049}@db.example.com/crm", refused("has a user or password longer than 4096 bytes of UTF-8")),
        ("sqlite:///shop.db", refused(f"is not a MySQL URL: {SPELLING}")),
        ("host=db.example.com user=app password=pw", refused(f"is not a MySQL URL: {SPELLING}")),
    ]
    for port in ("abc", "0", "65536", "99999", "-1", "+3306", "3306x", "%33306", "", " 3306", "٣", "1e3", "0x10"):
        cases.append((f"mysql://{base}:{port}/crm", refused("has a port that is not a number from 1 to 65535")))
    for string, (cls, message, code) in cases:
        e = refuses(lambda: parse(string), cls, message, code, "bind")
        for secret in (string, USER, PASSWORD, "hunter2", "utf8mb4", "elsewhere"):
            assert secret not in str(e), (string, secret)


def test_the_reader_and_the_argument_named_in_a_message_are_the_ones_called():
    refuses(
        lambda: parse("mysql://db.example.com/crm", "read_sql_table"),
        UnsupportedOperation,
        location(f"has no user: {SPELLING}", "read_sql_table"),
        "DATABASE_LOCATION_REFUSED",
        "bind",
    )
    refuses(
        lambda: parse("mysql://app@db.example.com/crm", "read_sql_query"),
        CredentialsError,
        "CREDENTIAL_UNBOUND: read_sql_query(con=...) has no password, which komira reads from the URL alone "
        f"(no option file, no environment): {SPELLING}",
        "CREDENTIAL_UNBOUND",
        "bind",
    )
    refuses(
        lambda: parse("mysql://db.example.com/crm", "read_database_uri", "uri"),
        UnsupportedOperation,
        location(f"has no user: {SPELLING.replace('con=', 'uri=')}", "read_database_uri", "uri"),
        "DATABASE_LOCATION_REFUSED",
        "bind",
    )


# --- the binding -----------------------------------------------------------------


def wire_params(binding):
    return [(p.key, p.tag, p.s, p.i, p.f) for p in binding.params]


def learned():
    return [field("id", arrow_id("int64"), True), field("name", arrow_id("string"), True)]


def test_the_table_binding_holds_the_typed_fields_of_the_read():
    conn = parse(BASE)
    binding = _db.mysql_table_binding(conn, "orders", learned())
    assert binding.kind_id == TABLE_KIND_ID, binding.kind_id
    assert binding.kind_name == "komira.mysql.table"
    assert binding.name == "mysql://db.example.com:3306/crm table=orders"
    assert wire_params(binding) == [
        ("database", vocab.PARAM_STR, "crm", 0, 0.0),
        ("host", vocab.PARAM_STR, "db.example.com", 0, 0.0),
        ("port", vocab.PARAM_I64, "", 3306, 0.0),
        ("table", vocab.PARAM_STR, "orders", 0, 0.0),
        ("tls", vocab.PARAM_STR, "verify-full", 0, 0.0),
    ]
    assert binding.fingerprint == TABLE_GOLDEN and binding.structural_id == TABLE_GOLDEN
    params = {
        "host": ("str", "db.example.com"),
        "port": ("i64", 3306),
        "database": ("str", "crm"),
        "tls": ("str", "verify-full"),
        "table": ("str", "orders"),
    }
    assert binding.fingerprint == _db.fingerprint("komira.mysql.table", params)
    assert list(binding.schema.fields) == learned()
    assert binding.HasField("access") and binding.access.credential == APP_NAME_OF_MARKER
    assert [f.name for f, _ in binding.access.ListFields()] == ["credential"]
    gate = binding.pushdown_gate
    assert gate.mode == vocab.GATE_SHAPED and gate.allowed_binary_ops == 63
    assert gate.allow_and_recurse and gate.allow_in_list and not gate.require_stat_friendly_col
    assert binding.snapshot_policy == vocab.SNAPSHOT_NONE
    assert binding.orientation == vocab.SOURCE_KIND_COLUMNAR
    assert binding.variant_tag == vocab.SOURCE_VARIANT_BINDING


def test_the_query_binding_holds_the_typed_fields_of_the_read():
    binding = _db.mysql_query_binding(parse(BASE), QUERY_TEXT, learned())
    assert binding.kind_id == QUERY_KIND_ID, binding.kind_id
    assert binding.kind_name == "komira.mysql.query"
    assert binding.name == "mysql://db.example.com:3306/crm query"
    assert wire_params(binding) == [
        ("database", vocab.PARAM_STR, "crm", 0, 0.0),
        ("host", vocab.PARAM_STR, "db.example.com", 0, 0.0),
        ("port", vocab.PARAM_I64, "", 3306, 0.0),
        ("query", vocab.PARAM_STR, QUERY_TEXT, 0, 0.0),
        ("tls", vocab.PARAM_STR, "verify-full", 0, 0.0),
    ]
    assert binding.fingerprint == QUERY_GOLDEN and binding.structural_id == QUERY_GOLDEN
    assert binding.access.credential == APP_NAME_OF_MARKER
    assert [f.name for f, _ in binding.access.ListFields()] == ["credential"]


def test_the_kind_ids_are_the_fnv_hashes_of_the_kind_names():
    assert _db.kind_id("komira.mysql.table") == TABLE_KIND_ID
    assert _db.kind_id("komira.mysql.query") == QUERY_KIND_ID


def test_an_ipv6_host_is_the_bindings_host_without_brackets_and_the_names_host_with_them():
    conn = parse("mysql://app:pw@[::1]:3306/shop")
    table = _db.mysql_table_binding(conn, "orders", learned())
    query = _db.mysql_query_binding(conn, QUERY_TEXT, learned())
    assert table.name == "mysql://[::1]:3306/shop table=orders"
    assert query.name == "mysql://[::1]:3306/shop query"
    for binding in (table, query):
        assert ("host", vocab.PARAM_STR, "::1", 0, 0.0) in wire_params(binding), wire_params(binding)


def test_the_fingerprint_is_the_params_and_not_the_login():
    one = _db.mysql_table_binding(parse("mysql://app:one@db.example.com/crm"), "orders")
    two = _db.mysql_table_binding(parse("mysql://other:two@db.example.com/crm"), "orders")
    assert one.fingerprint == two.fingerprint
    assert one.access.credential != two.access.credential
    assert one.fingerprint != _db.mysql_table_binding(parse("mysql://app:one@db.example.com:3307/crm"), "orders").fingerprint
    assert one.fingerprint != _db.mysql_table_binding(parse("mysql://app:one@db.example.com/other"), "orders").fingerprint
    assert one.fingerprint != _db.mysql_table_binding(parse(BASE), "Orders").fingerprint


def test_a_text_that_is_not_utf8_is_not_put_in_a_mysql_binding():
    conn = parse(BASE)
    e = raised(lambda: _db.mysql_table_binding(conn, "a\ud800"))
    assert type(e) is ValueError and str(e) == "table is not valid UTF-8", repr(e)
    e = raised(lambda: _db.mysql_query_binding(conn, "SELECT '\ud800'"))
    assert type(e) is ValueError and str(e) == "query is not valid UTF-8", repr(e)


def typed_table_binding_of(host, port, database, tls, table, credential, fingerprint):
    """The binding of a table read written out from its typed fields alone."""
    return pb.WireScanBinding(
        kind_id=TABLE_KIND_ID,
        kind_name="komira.mysql.table",
        name=f"mysql://{host}:{port}/{database} table={table}",
        params=[
            pb.WireParam(key="database", tag=vocab.PARAM_STR, s=database),
            pb.WireParam(key="host", tag=vocab.PARAM_STR, s=host),
            pb.WireParam(key="port", tag=vocab.PARAM_I64, i=port),
            pb.WireParam(key="table", tag=vocab.PARAM_STR, s=table),
            pb.WireParam(key="tls", tag=vocab.PARAM_STR, s=tls),
        ],
        schema=pb.WireSchema(),
        fingerprint=fingerprint,
        structural_id=fingerprint,
        pushdown_gate=pb.WirePushdownGate(
            mode=vocab.GATE_SHAPED, allowed_binary_ops=63, allow_and_recurse=True, allow_in_list=True
        ),
        snapshot_policy=vocab.SNAPSHOT_NONE,
        orientation=vocab.SOURCE_KIND_COLUMNAR,
        variant_tag=vocab.SOURCE_VARIANT_BINDING,
        access=bound_source_pb2.WireSourceAccess(credential=credential),
    )


class Stub:
    """A session that records what the plan door is given."""

    def __init__(self):
        self.calls = []

    def _plan_stream(self, plan):
        self.calls.append(plan)
        return "result"


def _state_of(obj):
    """Every attribute `obj` holds: its slots, through every class it derives from."""
    names = [n for cls in type(obj).__mro__ for n in getattr(cls, "__slots__", ())]
    return {n: getattr(obj, n, None) for n in names}


def test_uri_plan_has_only_typed_fields():
    spellings = [
        f"mysql://{USER}:{PASSWORD}@db.example.com:3306/crm",
        f"mysql://{USER}:{PASSWORD}@db.example.com/crm",
        f"mysql+pymysql://{USER}:{PASSWORD}@db.example.com/crm",
        f"MYSQL://{USER}:{PASSWORD}@d%62.example.com:3306/%63rm",
        f"mysql://{USER}:{PASSWORD}2@db.example.com/crm",
        f"mysql://{USER}:%70%77@db.example.com/crm",
    ]
    name = parse(spellings[0]).credential_name()
    golden = typed_table_binding_of("db.example.com", 3306, "crm", "verify-full", "orders", name, 0)
    golden.fingerprint = golden.structural_id = _db.fingerprint(
        "komira.mysql.table",
        {
            "host": ("str", "db.example.com"),
            "port": ("i64", 3306),
            "database": ("str", "crm"),
            "tls": ("str", "verify-full"),
            "table": ("str", "orders"),
        },
    )
    assert golden.fingerprint == TABLE_GOLDEN
    wire = []
    for string in spellings:
        binding = _db.mysql_table_binding(parse(string), "orders")
        assert binding == golden, string
        wire.append(binding.SerializeToString(deterministic=True))
    assert len(set(wire)) == 1, "the spellings of one login gave different bytes"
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
        "access",
    }
    assert [p.key for p in binding.params] == ["database", "host", "port", "table", "tls"]
    assert [f.name for f, _ in binding.access.ListFields()] == ["credential"]
    assert binding.access.credential == name

    query = _db.mysql_query_binding(parse(spellings[0]), QUERY_TEXT)
    assert [p.key for p in query.params] == ["database", "host", "port", "query", "tls"]
    assert [f.name for f, _ in query.access.ListFields()] == ["credential"]

    # The plan the reader builds: the probe, the frame's plan, their text and every repr.
    conn = parse(spellings[0])
    learned_binding = _db.mysql_table_binding(conn, "orders", learned())
    session = Stub()
    frame = _db._frame(session, learned_binding, None)
    probe = _db.probe_envelope(_db.mysql_table_binding(conn, "orders"))
    encoded = encode_plan(frame._plan, frame._sources)
    assert probe.format_version == ACCESS_FORMAT_VERSION == 6
    assert encoded.format_version == ACCESS_FORMAT_VERSION
    seen = [
        learned_binding.SerializeToString(),
        probe.SerializeToString(),
        encoded.SerializeToString(),
        text_format.MessageToString(learned_binding).encode(),
        text_format.MessageToString(probe).encode(),
        text_format.MessageToString(encoded).encode(),
        repr(conn).encode(),
        repr(frame).encode(),
        str(_state_of(frame)).encode(),
        repr(learned_binding).encode(),
    ]
    for blob in seen:
        for secret in (PASSWORD, USER, spellings[0], "pw_marker", "uzr_marker", "mysql+", "@db.example.com"):
            assert secret.encode() not in blob, secret


def test_the_probe_of_a_mysql_read_is_a_limit_of_zero_in_a_version_6_envelope():
    binding = _db.mysql_query_binding(parse(BASE), QUERY_TEXT)
    envelope = _db.probe_envelope(binding)
    assert envelope.format_version == 6
    plan = envelope.plan
    assert plan.WhichOneof("node") == "limit" and (plan.limit.n, plan.limit.offset) == (0, 0)
    child = plan.limit.child
    assert child.WhichOneof("node") == "scan" and list(child.scan.schema.fields) == []
    assert child.scan.source.binding == binding
    assert child.scan.source.binding.access.credential == parse(BASE).credential_name()
    assert pb.WirePlanEnvelope.FromString(envelope.SerializeToString()) == envelope


def test_the_scan_key_of_a_mysql_frame_names_the_credential_so_two_logins_are_two_scans():
    one = _db._frame(Stub(), _db.mysql_table_binding(parse(BASE), "orders", learned()), None)
    two = _db._frame(
        Stub(), _db.mysql_table_binding(parse("mysql://other:pw@db.example.com:3306/crm"), "orders", learned()), None
    )
    assert list(one._sources) != list(two._sources)
    key = list(one._sources)[0]
    assert key == f"mysql://db.example.com:3306/crm table=orders#{TABLE_GOLDEN:016x}@" + parse(BASE).credential_name()
    assert one.columns == ["id", "name"]


# --- the fields the probe's schema becomes ---------------------------------------


class Column:
    def __init__(self, name, text="int64"):
        self.name, self.type, self.nullable = name, Typed(text), True


class Typed:
    """What pyarrow says of a type."""

    def __init__(self, text):
        self.text = text

    def __str__(self):
        return self.text


def test_a_decimal_column_is_the_field_the_engines_decimal128_encodes():
    got = _db.learned_fields([Column("price", "decimal128(10, 2)"), Column("big", "decimal128(38, 0)")])
    want = [
        pb.WireField(
            name=name,
            arrow_type_id=arrow_id("decimal128"),
            dtype_code=vocab._DT_INVALID,
            nullable=True,
            decimal_precision=precision,
            decimal_scale=scale,
            dict_index_type_id=DICT_INDEX_INT32,
        )
        for name, precision, scale in (("price", 10, 2), ("big", 38, 0))
    ]
    assert got == want
    assert [f.SerializeToString(deterministic=True) for f in got] == [f.SerializeToString(deterministic=True) for f in want]


def test_a_timestamp_with_a_time_zone_is_the_field_the_engines_timestamp_encodes():
    (got,) = _db.learned_fields([Column("seen", "timestamp[us, tz=UTC]")])
    want = pb.WireField(
        name="seen",
        arrow_type_id=arrow_id("timestamp_us"),
        dtype_code=vocab._DT_INT64,
        nullable=True,
        tz="UTC",
        dict_index_type_id=DICT_INDEX_INT32,
    )
    assert got == want and got.SerializeToString(deterministic=True) == want.SerializeToString(deterministic=True)
    (naive,) = _db.learned_fields([Column("at", "timestamp[us]")])
    assert naive.tz == "" and naive.arrow_type_id == arrow_id("timestamp_us")


def test_a_column_of_another_time_zone_or_a_wider_decimal_is_refused_by_name():
    for text in ("timestamp[us, tz=Europe/Paris]", "decimal256(50, 2)"):
        refuses(
            lambda: _db.learned_fields([Column("c", text)]),
            UnsupportedOperation,
            f"the database answered the column 'c' as Arrow type {text}, which a scan of a database does not "
            "read: cast it in the query",
        )


# --- the readers on a session that records its calls -----------------------------


class Reader:
    def __init__(self, columns):
        self.schema = columns
        self.closed = False

    def close(self):
        self.closed = True


class Answer:
    def __init__(self, columns):
        self.columns = columns

    def to_reader(self):
        return Reader(self.columns)


class Recording(Session):
    """A session with no library: it records the credentials sealed and the
    plans probed, in order, and answers each probe from `answers` (a list of
    columns, or an exception to raise)."""

    def __init__(self, answers):
        self.events = []
        self.answers = list(answers)

    def _seal_credential(self, credential):
        self.events.append(("seal", credential))

    def _plan_stream(self, plan):
        self.events.append(("plan", plan))
        answer = self.answers.pop(0)
        if isinstance(answer, Exception):
            raise answer
        return Answer(answer)


def columns(*names):
    return [Column(n) for n in names]


def probed(session, index):
    """The binding of the `index`th event, a probe."""
    kind, plan = session.events[index]
    assert kind == "plan"
    envelope = pb.WirePlanEnvelope.FromString(plan)
    assert envelope.format_version == 6
    return envelope.plan.limit.child.scan.source.binding


def kinds(session):
    return [kind for kind, _ in session.events]


def test_the_login_is_sealed_as_a_password_credential_before_the_probe():
    session = Recording([columns("id", "total")])
    df = komira.read_sql_query(QUERY_TEXT, BASE, session=session)
    assert kinds(session) == ["seal", "plan"]
    credential = session.events[0][1]
    assert credential._definition() == (9, APP_NAME_OF_MARKER, ((14, USER), (15, PASSWORD)))
    assert repr(credential) == f"_PasswordCredential('{APP_NAME_OF_MARKER}', user='{USER}', password=<set>)"
    binding = probed(session, 1)
    assert binding.kind_name == "komira.mysql.query" and binding.access.credential == APP_NAME_OF_MARKER
    assert df.columns == ["id", "total"]
    assert df.dtypes == {"id": "int64", "total": "int64"}
    scan = encode_plan(df._plan, df._sources).plan.scan.source.binding
    assert scan.kind_name == "komira.mysql.query" and scan.access.credential == APP_NAME_OF_MARKER
    assert encode_plan(df._plan, df._sources).format_version == 6


def test_read_sql_table_reads_the_name_as_written_and_selects_columns():
    session = Recording([columns("id"), columns("id", "total")])
    komira.read_sql_table("Orders", BASE, session=session)
    binding = probed(session, 1)
    assert binding.kind_name == "komira.mysql.table"
    assert [(p.key, p.s) for p in binding.params if p.key == "table"] == [("table", "Orders")]
    df = komira.read_sql_table("Orders", BASE, columns=["total", "id"], session=session)
    assert df.columns == ["total", "id"]
    assert kinds(session) == ["seal", "plan", "seal", "plan"], session.events


def test_read_sql_reads_a_table_first_and_a_query_when_there_is_no_such_table():
    missing = KomiraError(
        "DATABASE_TABLE_NOT_FOUND: describe mysql://db.example.com:3306/crm table=x",
        code="DATABASE_TABLE_NOT_FOUND",
        step="bind",
    )
    session = Recording([columns("id")])
    df = komira.read_sql("orders", BASE, session=session)
    assert kinds(session) == ["seal", "plan"]
    assert probed(session, 1).kind_name == "komira.mysql.table" and df.columns == ["id"]

    session = Recording([missing, columns("n")])
    df = komira.read_sql("SELECT 1 AS n", BASE, session=session)
    assert kinds(session) == ["seal", "plan", "plan"]
    assert probed(session, 1).kind_name == "komira.mysql.table"
    assert probed(session, 2).kind_name == "komira.mysql.query"
    assert df.columns == ["n"]

    other = KomiraError("DATABASE_AUTH_FAILED: connect", code="DATABASE_AUTH_FAILED", step="bind")
    session = Recording([other])
    assert raised(lambda: komira.read_sql("orders", BASE, session=session)) is other
    assert kinds(session) == ["seal", "plan"]

    session = Recording([missing])
    refuses(
        lambda: komira.read_sql("SELECT 1", BASE, columns=["n"], session=session),
        UnsupportedOperation,
        "read_sql(columns=...) names a query, not a table: columns applies to a table name only; "
        "select the columns in the query",
    )
    assert kinds(session) == ["seal", "plan"]


def test_a_probe_that_fails_leaves_the_login_sealed_and_raises_the_engines_error():
    failure = CredentialsError("DATABASE_AUTH_FAILED: connect mysql://db.example.com:3306/crm credential=x", code="DATABASE_AUTH_FAILED", step="bind")
    session = Recording([failure])
    assert raised(lambda: komira.read_sql_query(QUERY_TEXT, BASE, session=session)) is failure
    assert kinds(session) == ["seal", "plan"]


def test_a_refused_string_or_argument_seals_nothing_and_probes_nothing():
    session = Recording([])
    for call in (
        lambda: komira.read_sql_query(QUERY_TEXT, "mysql://db.example.com/crm", session=session),
        lambda: komira.read_sql_table("t", f"mysql://{USER}@db.example.com/crm", session=session),
        lambda: komira.read_sql("t", BASE + "?ssl-mode=required", session=session),
        lambda: komira.read_sql_query(QUERY_TEXT, BASE, params=[1], session=session),
        lambda: komira.read_sql_query(QUERY_TEXT, BASE, params=[], session=session),
        lambda: komira.read_sql("t", BASE, params=(1,), session=session),
        lambda: komira.read_sql_query(QUERY_TEXT, BASE, index_col="id", session=session),
        lambda: komira.read_sql_query(QUERY_TEXT, BASE, chunksize=10, session=session),
        lambda: komira.read_sql_table("t", BASE, schema="shop", session=session),
        lambda: komira.read_sql_table("t", BASE, columns="id", session=session),
        lambda: kpl.read_database_uri(QUERY_TEXT, BASE, partition_on="id", partition_num=2, session=session),
        lambda: kpl.read_database(QUERY_TEXT, BASE + "?x=1", session=session),
        lambda: kpl.read_database_uri(QUERY_TEXT, BASE, engine="connectorx", session=session),
    ):
        e = raised(call)
        assert isinstance(e, (KomiraError, TypeError)), repr(e)
        assert PASSWORD not in str(e) and USER not in str(e), str(e)
    assert session.events == []


def test_the_reader_arguments_mysql_does_not_read_are_refused_by_full_message():
    session = Recording([])
    for reader, call in (
        ("read_sql", lambda: komira.read_sql("t", BASE, params=[1], session=session)),
        ("read_sql_query", lambda: komira.read_sql_query("SELECT 1", BASE, params=[1], session=session)),
    ):
        refuses(
            call,
            UnsupportedOperation,
            f"{reader}(params=...) is not read on MySQL, whose COM_QUERY takes no parameters: "
            "write the values into the query text",
        )
    refuses(
        lambda: komira.read_sql_table("t", BASE, schema="shop", session=session),
        UnsupportedOperation,
        "read_sql_table(schema=...) is read on Postgres only; name the table without a schema",
    )
    refuses(
        lambda: komira.read_sql_query("SELECT 1", BASE, chunksize=5, session=session),
        UnsupportedOperation,
        "read_sql_query(chunksize=5) reads the result in chunks, which komira does not do here: run the frame with "
        ".materialize().to_reader(), which hands out batches",
    )
    refuses(
        lambda: kpl.read_database_uri("SELECT 1", BASE, partition_on="id", partition_num=2, session=session),
        UnsupportedOperation,
        "DATABASE_PARTITION_UNSUPPORTED: read_database_uri(partition_on=...) is not read on MySQL, which cannot "
        "share one snapshot between connections: read the query without partition_on",
        "DATABASE_PARTITION_UNSUPPORTED",
        "bind",
    )
    assert session.events == []


def test_the_polars_readers_read_a_mysql_query_and_keep_a_decimal():
    session = Recording([[Column("id"), Column("price", "decimal128(10, 2)")]])
    frame = kpl.read_database(QUERY_TEXT, BASE, session=session)
    assert kinds(session) == ["seal", "plan"]
    binding = probed(session, 1)
    assert binding.kind_name == "komira.mysql.query" and binding.access.credential == APP_NAME_OF_MARKER
    assert [(p.key, p.s) for p in binding.params if p.key == "query"] == [("query", QUERY_TEXT)]
    assert frame.columns == ["id", "price"]
    scan = frame._sources[list(frame._sources)[0]]
    fields = {f.name: f for f in scan.binding.schema.fields}
    assert (fields["price"].decimal_precision, fields["price"].decimal_scale) == (10, 2)

    session = Recording([columns("id")])
    again = kpl.read_database_uri(QUERY_TEXT, BASE, session=session)
    assert again.columns == ["id"] and kinds(session) == ["seal", "plan"]
    assert list(again._sources)[0].endswith("@" + APP_NAME_OF_MARKER)


def test_coerce_float_casts_a_decimal_column_to_float64_in_the_pandas_readers():
    price = [Column("id"), Column("price", "decimal128(10, 2)"), Column("seen", "timestamp[us, tz=UTC]")]
    for reader, call in (
        ("read_sql_query", lambda s, **kw: komira.read_sql_query(QUERY_TEXT, BASE, session=s, **kw)),
        ("read_sql_table", lambda s, **kw: komira.read_sql_table("orders", BASE, session=s, **kw)),
        ("read_sql", lambda s, **kw: komira.read_sql("orders", BASE, session=s, **kw)),
    ):
        df = call(Recording([price]))
        assert df.dtypes == {"id": "int64", "price": "float64", "seen": "timestamp_us"}, (reader, df.dtypes)
        df = call(Recording([price]), coerce_float=True)
        assert df.dtypes["price"] == "float64", reader
        df = call(Recording([price]), coerce_float=False)
        assert df.dtypes == {"id": "int64", "price": "decimal128", "seen": "timestamp_us"}, (reader, df.dtypes)
    df = komira.read_sql_table("orders", BASE, columns=["price"], session=Recording([price]))
    assert df.dtypes == {"price": "float64"}


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("mysql connection string: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
