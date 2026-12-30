"""The `postgresql:` connection string, the login it becomes and the binding it
builds (komira/_db.py) with no libkomira. Checked:

- every spelling of the string that is read gives its host, port, database,
  user, password and TLS mode: `postgres`, `postgresql` and
  `postgresql+<driver>` in any case, the port 5432 when absent, `sslmode`
  `verify-full` (the default) or `require`, percent-escapes decoded as UTF-8
  in the user, password, host and database, an IPv6 host in brackets (also
  one that starts with a hex letter, `fd00::1`, which the binding carries as
  written);
- every string that is refused, by type, code, step and full message, and no
  message holds the string, the user or the password: no user, no password
  (`CREDENTIAL_UNBOUND`), no database, a path of more than one segment, no
  host, a bad port, a Unix-domain socket host, a host or database shaped like
  a connection string, a query parameter other than `sslmode`, an `sslmode`
  of another value or given twice, a fragment, an escape that is not UTF-8, a
  NUL, a login that is too long;
- the credential's name: `uri.` and the first 16 hex digits of the SHA-256 of
  `postgresql://<user>@<host>:<port>/<database>`, against digests worked out
  by hand, the same for every spelling of the scheme and of the TLS mode, and
  different for another user, host, port or database;
- the binding: the kinds' ids and names, the params typed and sorted by key,
  the fingerprint of the params fold, and an `access` holding the credential's
  name and nothing else; the probe plan of format version 6;
- `test_uri_plan_has_only_typed_fields`: the plan holds typed fields only, the
  same bytes for every spelling and for any password, and the password, the
  user and the string are in no byte of the binding, the probe, the frame's
  plan, their text, or a repr;
- the readers on a session that records its calls: the password credential is
  sealed (kind, name, user, password) before the probe, a refusal seals
  nothing, `read_sql` tries the table and then the query, `schema` defaults to
  `public`, `params` is refused, and a string of an unread server is still refused.

    test_postgres_connection_string.py
"""

import sys

from google.protobuf import text_format

import komira
from komira import _db, _ops
from komira._errors import CredentialsError, KomiraError, UnsupportedOperation
from komira._plan import encode_plan
from komira._plan._rel import ACCESS_FORMAT_VERSION, FORMAT_VERSION
from komira._plan._wire import arrow_id, field, pb, vocab
from komira._session import Session
from komira.plan.v1 import bound_source_pb2

SPELLING = 'pass con="postgresql://<user>:<password>@<host>[:<port>]/<database>"'
USER = "uzr_marker"
PASSWORD = "pw_marker_8f3a"
BASE = f"postgresql://{USER}:{PASSWORD}@db.example.com:5432/crm"
TABLE_KIND_ID = 2748951071
QUERY_KIND_ID = 2501594659
TABLE_GOLDEN = 18170455767840561102
QUERY_GOLDEN = 11907660263214471446
QUERY_TEXT = "SELECT id FROM orders"
# SHA-256 of `postgresql://app@db.example.com:5432/crm`, first 16 hex digits.
APP_NAME = "uri.96ad63487a1b6ea8"
# SHA-256 of the login text of user `ann smith` on host `::1`, port 6543, database `my_db`.
ANN_NAME = "uri.2531743d1e15bf60"
# SHA-256 of `postgresql://p@q@db.example.com:5432/crm`.
AT_NAME = "uri.40f5df8aef591802"


APP_NAME_OF_MARKER = _db.parse_postgres_connection(BASE, "read_sql").credential_name()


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


def parse(con, reader="read_sql"):
    return _db.parse_postgres_connection(con, reader)


def fields_of(parsed):
    return (parsed.host, parsed.port, parsed.database, parsed.user, parsed.password, parsed.tls)


def location(reason, reader="read_sql"):
    return f"DATABASE_LOCATION_REFUSED: {reader}(con=...) {reason}"


# --- the strings that are read ---------------------------------------------------


def test_every_spelling_of_the_string_gives_its_parsed_fields():
    want = {
        "postgresql://app:pw@db.example.com:5432/crm": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "postgres://app:pw@db.example.com/crm": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "postgresql://app:pw@db.example.com:6543/crm": ("db.example.com", 6543, "crm", "app", "pw", "verify-full"),
        "postgresql+psycopg://app:pw@db.example.com/crm": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "postgresql+asyncpg://app:pw@db.example.com/crm": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "postgres+psycopg2://app:pw@db.example.com/crm": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "POSTGRESQL://app:pw@db.example.com/crm": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "PostgreSQL+PsycoPG://app:pw@db.example.com/crm": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "postgresql://app:pw@db.example.com/crm?sslmode=require": ("db.example.com", 5432, "crm", "app", "pw", "require"),
        "postgresql://app:pw@db.example.com/crm?sslmode=verify-full": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "postgresql://app:pw@db.example.com/crm?sslmode=requ%69re": ("db.example.com", 5432, "crm", "app", "pw", "require"),
        "postgresql://app:pw@db.example.com/crm?ssl%6Dode=require": ("db.example.com", 5432, "crm", "app", "pw", "require"),
        "postgres://app:pw@127.0.0.1:55432/crm": ("127.0.0.1", 55432, "crm", "app", "pw", "verify-full"),
        "postgresql://app:pw@[::1]:6543/crm": ("::1", 6543, "crm", "app", "pw", "verify-full"),
        "postgresql://app:pw@[::1]/crm": ("::1", 5432, "crm", "app", "pw", "verify-full"),
        "postgresql://ann%20smith:p%40ss%2F%3A%23@[::1]:6543/my%5Fdb": ("::1", 6543, "my_db", "ann smith", "p@ss/:#", "verify-full"),
        "postgresql://app:pw@[fd00::1]/crm": ("fd00::1", 5432, "crm", "app", "pw", "verify-full"),
        "postgresql://app:pw@[fe80::1]:6543/crm": ("fe80::1", 6543, "crm", "app", "pw", "verify-full"),
        "postgresql://app:caf%C3%A9@db.example.com/d%C3%A9": ("db.example.com", 5432, "dé", "app", "café", "verify-full"),
        "postgresql://app:a:b@db.example.com/crm": ("db.example.com", 5432, "crm", "app", "a:b", "verify-full"),
        "postgresql://p:a@b@db.example.com/crm": ("db.example.com", 5432, "crm", "p", "a@b", "verify-full"),
        "postgresql://app:pw@d%62.example.com/crm": ("db.example.com", 5432, "crm", "app", "pw", "verify-full"),
        "postgresql://app:pw@db.example.com:5432/Crm_2": ("db.example.com", 5432, "Crm_2", "app", "pw", "verify-full"),
        "postgresql://app:pw@db.example.com:65535/crm": ("db.example.com", 65535, "crm", "app", "pw", "verify-full"),
        "postgresql://app:pw@db.example.com:1/crm": ("db.example.com", 1, "crm", "app", "pw", "verify-full"),
    }
    for string, fields in want.items():
        assert fields_of(parse(string)) == fields, string


def test_names_postgres_tells_the_spellings_of_the_scheme_from_every_other_value():
    for string in ("postgres://db.example.com/d", "postgresql://db.example.com/d", "postgresql+psycopg://db.example.com/d", "POSTGRES://db.example.com/d", "Postgresql+x://db.example.com/d"):
        assert _db.names_postgres(string), string
    for value in ("sqlite:///a.db", "mysql://db.example.com/d", "postgresqlx://db.example.com/d", "postgresql+://db.example.com/d", "postgresql:h/d", "", None, 5, b"postgres://db.example.com/d"):
        assert not _db.names_postgres(value), repr(value)


def test_the_connection_shows_its_location_and_never_its_user_or_password():
    conn = parse(BASE + "?sslmode=require")
    assert conn.location() == "postgres://db.example.com:5432/crm"
    shown = repr(conn)
    assert shown == "PostgresConnection(host='db.example.com', port=5432, database='crm', tls='require')", shown
    assert USER not in shown and PASSWORD not in shown


# --- the credential's name -------------------------------------------------------


def test_the_credential_name_is_the_digest_of_the_login_and_the_location():
    assert parse("postgresql://app:pw@db.example.com:5432/crm").credential_name() == APP_NAME
    assert parse("postgresql://ann%20smith:pw@[::1]:6543/my%5Fdb").credential_name() == ANN_NAME
    assert parse("postgresql://p%40q:pw@db.example.com/crm").credential_name() == AT_NAME


def test_the_credential_name_does_not_depend_on_the_password_the_scheme_or_the_tls_mode():
    names = {
        parse(s).credential_name()
        for s in (
            "postgresql://app:one@db.example.com/crm",
            "postgresql://app:two@db.example.com:5432/crm",
            "postgres://app:one@db.example.com/crm",
            "postgresql+psycopg://app:one@db.example.com/crm",
            "POSTGRESQL://app:one@db.example.com/crm",
            "postgresql://app:one@db.example.com/crm?sslmode=require",
        )
    }
    assert names == {APP_NAME}, names


def test_the_credential_name_changes_with_the_user_the_host_the_port_and_the_database():
    names = [
        parse(s).credential_name()
        for s in (
            "postgresql://app:pw@db.example.com/crm",
            "postgresql://other:pw@db.example.com/crm",
            "postgresql://app:pw@other.example.com/crm",
            "postgresql://app:pw@db.example.com:6543/crm",
            "postgresql://app:pw@db.example.com/other",
        )
    ]
    assert len(set(names)) == 5, names
    for name in names:
        assert name.startswith("uri.") and len(name) == 20 and name[4:] == name[4:].lower(), name
        assert set(name[4:]) <= set("0123456789abcdef"), name


# --- the strings that are refused ------------------------------------------------


def test_every_refusal_has_its_full_message_and_never_holds_the_string_the_user_or_the_password():
    base = f"{USER}:{PASSWORD}@db.example.com"
    unbound = (
        CredentialsError,
        "CREDENTIAL_UNBOUND: read_sql(con=...) has no password, which komira reads from the URL alone "
        f"(no ~/.pgpass, no environment): {SPELLING}",
        "CREDENTIAL_UNBOUND",
    )

    def refused(reason):
        return (UnsupportedOperation, location(reason), "DATABASE_LOCATION_REFUSED")

    shaped_host = "has a host that holds one of @ / ? # = a space or a control character"
    shaped_database = "has a database name that holds one of @ / ? # = a space or a control character"
    def unknown(position):
        return refused(
            f"has a query parameter other than sslmode at position {position}, "
            "which komira does not read on postgres: remove it"
        )

    other_mode = (
        "has an sslmode other than verify-full or require, which komira does not read: "
        "write sslmode=verify-full (the default) or sslmode=require"
    )
    cases = [
        (f"postgresql://{USER}@db.example.com/crm", unbound),
        (f"postgresql://{USER}:@db.example.com/crm", unbound),
        (f"postgresql://{USER}:@db.example.com/crm?sslmode=require", unbound),
        ("postgresql://db.example.com/crm", refused(f"has no user: {SPELLING}")),
        (f"postgresql://:{PASSWORD}@db.example.com/crm", refused(f"has no user: {SPELLING}")),
        ("postgresql://@db.example.com/crm", refused(f"has no user: {SPELLING}")),
        (f"postgresql://{base}", refused(f"names no database: {SPELLING}")),
        (f"postgresql://{base}/", refused(f"names no database: {SPELLING}")),
        (f"postgresql://{base}/?sslmode=require", refused(f"names no database: {SPELLING}")),
        (f"postgresql://{base}/crm/other", refused("has more than one segment after the host: the database name is the only one")),
        (f"postgresql://{USER}:{PASSWORD}@/crm", refused(f"has no host: {SPELLING}")),
        (f"postgresql://{USER}:{PASSWORD}@:5432/crm", refused(f"has no host: {SPELLING}")),
        (
            f"postgresql://{USER}:{PASSWORD}@%2Fvar%2Frun%2Fpostgresql/crm",
            refused("has a Unix-domain socket as its host, which komira does not read: name a host and a port"),
        ),
        (
            f"postgresql://{USER}:{PASSWORD}@%2fvar%2frun:5432/crm",
            refused("has a Unix-domain socket as its host, which komira does not read: name a host and a port"),
        ),
        (f"postgresql://{USER}:{PASSWORD}@h%40x/crm", refused(shaped_host)),
        (f"postgresql://{USER}:{PASSWORD}@h%3Dx/crm", refused(shaped_host)),
        (f"postgresql://{USER}:{PASSWORD}@h%3Fx/crm", refused(shaped_host)),
        (f"postgresql://{USER}:{PASSWORD}@h%23x/crm", refused(shaped_host)),
        (f"postgresql://{USER}:{PASSWORD}@h%20x/crm", refused(shaped_host)),
        (f"postgresql://{USER}:{PASSWORD}@h%00x/crm", refused(shaped_host)),
        (f"postgresql://{USER}:{PASSWORD}@a%2Fb/crm", refused(shaped_host)),
        (
            f"postgresql://{USER}:{PASSWORD}@::1/crm",
            refused("has a host with a ':' outside brackets: write an IPv6 address as [::1]"),
        ),
        (
            f"postgresql://{USER}:{PASSWORD}@[::1/crm",
            refused(f"has a host that opens a '[' and does not close it before the port: {SPELLING}"),
        ),
        (
            f"postgresql://{USER}:{PASSWORD}@[::1]x/crm",
            refused(f"has a host that opens a '[' and does not close it before the port: {SPELLING}"),
        ),
        (f"postgresql://{base}/my%2Fdb", refused(shaped_database)),
        (f"postgresql://{base}/d%3Fb", refused(shaped_database)),
        (f"postgresql://{base}/d%40b", refused(shaped_database)),
        (f"postgresql://{base}/d%3Db", refused(shaped_database)),
        (f"postgresql://{base}/d%23b", refused(shaped_database)),
        (f"postgresql://{base}/my%20db", refused(shaped_database)),
        (f"postgresql://{base}/crm?application_name=x", unknown(1)),
        (f"postgresql://{base}/crm?connect_timeout=3", unknown(1)),
        (f"postgresql://{base}/crm?user=other&password=hunter2", unknown(1)),
        (f"postgresql://{base}/crm?sslmode=require&host=elsewhere", unknown(2)),
        (f"postgresql://{base}/crm?application%5Fname=x", unknown(1)),
        (f"postgresql://{base}/crm?hunter2", unknown(1)),
        (f"postgresql://{base}/crm?sslmode=require&hunter%32", unknown(2)),
        (f"postgresql://{base}/crm?", refused("has an empty query parameter: remove it")),
        (f"postgresql://{base}/crm?&sslmode=require", refused("has an empty query parameter: remove it")),
        (f"postgresql://{base}/crm?=require", refused("has an empty query parameter: remove it")),
        (f"postgresql://{base}/crm?sslmode=disable", refused(other_mode)),
        (f"postgresql://{base}/crm?sslmode=prefer", refused(other_mode)),
        (f"postgresql://{base}/crm?sslmode=verify-ca", refused(other_mode)),
        (f"postgresql://{base}/crm?sslmode=REQUIRE", refused(other_mode)),
        (f"postgresql://{base}/crm?sslmode=", refused(other_mode)),
        (f"postgresql://{base}/crm?sslmode", refused(other_mode)),
        (f"postgresql://{base}/crm?sslmode=require&sslmode=require", refused("has sslmode more than once: write it once")),
        (f"postgresql://{base}/crm#frag", refused("has a fragment: remove it, and write a '#' in the password as %23")),
        (f"postgresql://{USER}:pw%23x@db.example.com/crm#", refused("has a fragment: remove it, and write a '#' in the password as %23")),
        (f"postgresql://{USER}:{PASSWORD}%FF@db.example.com/crm", refused("has a percent-escape that is not valid UTF-8")),
        (f"postgresql://{USER}%FF:{PASSWORD}@db.example.com/crm", refused("has a percent-escape that is not valid UTF-8")),
        (f"postgresql://{USER}:{PASSWORD}%00@db.example.com/crm", refused("has a user or password that holds a NUL character")),
        (f"postgresql://{USER}%00:{PASSWORD}@db.example.com/crm", refused("has a user or password that holds a NUL character")),
        (
            f"postgresql://{USER}:{'a' * 4097}@db.example.com/crm",
            refused("has a user or password longer than 4096 bytes of UTF-8"),
        ),
        (
            f"postgresql://{'u' * 4097}:{PASSWORD}@db.example.com/crm",
            refused("has a user or password longer than 4096 bytes of UTF-8"),
        ),
        (
            f"postgresql://{USER}:{'é' * 2049}@db.example.com/crm",
            refused("has a user or password longer than 4096 bytes of UTF-8"),
        ),
        ("sqlite:///shop.db", refused(f"is not a Postgres URL: {SPELLING}")),
        ("host=db.example.com user=app password=pw", refused(f"is not a Postgres URL: {SPELLING}")),
    ]
    for port in ("abc", "0", "65536", "99999", "-1", "+5432", "5432x", "%35432", "", " 5432", "٣", "1e3", "0x10"):
        cases.append((f"postgresql://{base}:{port}/crm", refused("has a port that is not a number from 1 to 65535")))
    for string, (cls, message, code) in cases:
        e = refuses(lambda: parse(string), cls, message, code, "bind")
        for secret in (string, USER, PASSWORD, "hunter2"):
            assert secret not in str(e), (string, secret)


def test_the_reader_named_in_a_message_is_the_one_called():
    refuses(
        lambda: parse("postgresql://db.example.com/crm", "read_sql_table"),
        UnsupportedOperation,
        location(f"has no user: {SPELLING}", "read_sql_table"),
        "DATABASE_LOCATION_REFUSED",
        "bind",
    )
    refuses(
        lambda: parse("postgresql://app@db.example.com/crm", "read_sql_query"),
        CredentialsError,
        "CREDENTIAL_UNBOUND: read_sql_query(con=...) has no password, which komira reads from the URL alone "
        f"(no ~/.pgpass, no environment): {SPELLING}",
        "CREDENTIAL_UNBOUND",
        "bind",
    )


# --- the binding -----------------------------------------------------------------


def wire_params(binding):
    return [(p.key, p.tag, p.s, p.i, p.f) for p in binding.params]


def learned():
    return [field("id", arrow_id("int64"), True), field("name", arrow_id("string"), True)]


def test_the_table_binding_holds_the_typed_fields_of_the_read():
    conn = parse("postgresql://app:pw@db.example.com/crm?sslmode=require")
    binding = _db.postgres_table_binding(conn, "public", "orders", learned())
    assert binding.kind_id == TABLE_KIND_ID, binding.kind_id
    assert binding.kind_name == "komira.postgres.table"
    assert binding.name == "postgres://db.example.com:5432/crm table=public.orders"
    assert wire_params(binding) == [
        ("database", vocab.PARAM_STR, "crm", 0, 0.0),
        ("host", vocab.PARAM_STR, "db.example.com", 0, 0.0),
        ("port", vocab.PARAM_I64, "", 5432, 0.0),
        ("schema", vocab.PARAM_STR, "public", 0, 0.0),
        ("table", vocab.PARAM_STR, "orders", 0, 0.0),
        ("tls", vocab.PARAM_STR, "require", 0, 0.0),
    ]
    assert binding.fingerprint == TABLE_GOLDEN and binding.structural_id == TABLE_GOLDEN
    params = {
        "host": ("str", "db.example.com"),
        "port": ("i64", 5432),
        "database": ("str", "crm"),
        "tls": ("str", "require"),
        "schema": ("str", "public"),
        "table": ("str", "orders"),
    }
    assert binding.fingerprint == _db.fingerprint("komira.postgres.table", params)
    assert list(binding.schema.fields) == learned()
    assert binding.HasField("access") and binding.access.credential == APP_NAME
    assert [f.name for f, _ in binding.access.ListFields()] == ["credential"]
    gate = binding.pushdown_gate
    assert gate.mode == vocab.GATE_SHAPED and gate.allowed_binary_ops == 63
    assert gate.allow_and_recurse and gate.allow_in_list and not gate.require_stat_friendly_col
    assert binding.snapshot_policy == vocab.SNAPSHOT_NONE
    assert binding.orientation == vocab.SOURCE_KIND_COLUMNAR
    assert binding.variant_tag == vocab.SOURCE_VARIANT_BINDING


def test_an_ipv6_host_that_starts_with_a_letter_is_the_bindings_host_as_written():
    for host in ("fd00::1", "fe80::1"):
        conn = parse(f"postgresql://app:pw@[{host}]/crm")
        for binding in (
            _db.postgres_table_binding(conn, "public", "orders", learned()),
            _db.postgres_query_binding(conn, QUERY_TEXT, learned()),
        ):
            assert ("host", vocab.PARAM_STR, host, 0, 0.0) in wire_params(binding), (host, wire_params(binding))


def test_the_query_binding_holds_the_typed_fields_of_the_read():
    conn = parse("postgresql://app:pw@db.example.com/crm?sslmode=require")
    binding = _db.postgres_query_binding(conn, QUERY_TEXT, learned())
    assert binding.kind_id == QUERY_KIND_ID, binding.kind_id
    assert binding.kind_name == "komira.postgres.query"
    assert binding.name == "postgres://db.example.com:5432/crm query"
    assert wire_params(binding) == [
        ("database", vocab.PARAM_STR, "crm", 0, 0.0),
        ("host", vocab.PARAM_STR, "db.example.com", 0, 0.0),
        ("port", vocab.PARAM_I64, "", 5432, 0.0),
        ("query", vocab.PARAM_STR, QUERY_TEXT, 0, 0.0),
        ("tls", vocab.PARAM_STR, "require", 0, 0.0),
    ]
    assert binding.fingerprint == QUERY_GOLDEN and binding.structural_id == QUERY_GOLDEN
    assert binding.access.credential == APP_NAME
    assert [f.name for f, _ in binding.access.ListFields()] == ["credential"]


def test_the_kind_ids_are_the_fnv_hashes_of_the_kind_names():
    assert _db.kind_id("komira.postgres.table") == TABLE_KIND_ID
    assert _db.kind_id("komira.postgres.query") == QUERY_KIND_ID


def test_the_fingerprint_is_the_params_and_not_the_login():
    one = _db.postgres_table_binding(parse("postgresql://app:one@db.example.com/crm"), "public", "orders")
    two = _db.postgres_table_binding(parse("postgresql://other:two@db.example.com/crm"), "public", "orders")
    assert one.fingerprint == two.fingerprint
    assert one.access.credential != two.access.credential
    assert one.fingerprint != _db.postgres_table_binding(parse(BASE + "?sslmode=require"), "public", "orders").fingerprint
    assert one.fingerprint != _db.postgres_table_binding(parse(BASE), "sales", "orders").fingerprint
    assert one.fingerprint != _db.postgres_table_binding(parse(BASE), "public", "Orders").fingerprint


def test_a_text_that_is_not_utf8_is_not_put_in_a_postgres_binding():
    conn = parse(BASE)
    e = raised(lambda: _db.postgres_table_binding(conn, "public", "a\ud800"))
    assert type(e) is ValueError and str(e) == "table is not valid UTF-8", repr(e)
    e = raised(lambda: _db.postgres_table_binding(conn, "a\ud800", "orders"))
    assert type(e) is ValueError and str(e) == "schema is not valid UTF-8", repr(e)
    e = raised(lambda: _db.postgres_query_binding(conn, "SELECT '\ud800'"))
    assert type(e) is ValueError and str(e) == "query is not valid UTF-8", repr(e)


def typed_table_binding_of(host, port, database, tls, schema, table, credential, fingerprint):
    """The binding of a table read written out from its typed fields alone."""
    return pb.WireScanBinding(
        kind_id=TABLE_KIND_ID,
        kind_name="komira.postgres.table",
        name=f"postgres://{host}:{port}/{database} table={schema}.{table}",
        params=[
            pb.WireParam(key="database", tag=vocab.PARAM_STR, s=database),
            pb.WireParam(key="host", tag=vocab.PARAM_STR, s=host),
            pb.WireParam(key="port", tag=vocab.PARAM_I64, i=port),
            pb.WireParam(key="schema", tag=vocab.PARAM_STR, s=schema),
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
        f"postgresql://{USER}:{PASSWORD}@db.example.com:5432/crm",
        f"postgres://{USER}:{PASSWORD}@db.example.com/crm",
        f"postgresql+psycopg://{USER}:{PASSWORD}@db.example.com/crm?sslmode=verify-full",
        f"POSTGRESQL://{USER}:{PASSWORD}@d%62.example.com:5432/%63rm",
        f"postgresql://{USER}:{PASSWORD}2@db.example.com/crm",
        f"postgresql://{USER}:%70%77@db.example.com/crm",
    ]
    name = parse(spellings[0]).credential_name()
    golden = typed_table_binding_of("db.example.com", 5432, "crm", "verify-full", "public", "orders", name, 0)
    golden.fingerprint = golden.structural_id = _db.fingerprint(
        "komira.postgres.table",
        {
            "host": ("str", "db.example.com"),
            "port": ("i64", 5432),
            "database": ("str", "crm"),
            "tls": ("str", "verify-full"),
            "schema": ("str", "public"),
            "table": ("str", "orders"),
        },
    )
    wire = []
    for string in spellings:
        binding = _db.postgres_table_binding(parse(string), "public", "orders")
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
    assert [p.key for p in binding.params] == ["database", "host", "port", "schema", "table", "tls"]
    assert [f.name for f, _ in binding.access.ListFields()] == ["credential"]
    assert binding.access.credential == name

    query = _db.postgres_query_binding(parse(spellings[0]), QUERY_TEXT)
    assert [p.key for p in query.params] == ["database", "host", "port", "query", "tls"]
    assert [f.name for f, _ in query.access.ListFields()] == ["credential"]

    # The plan the reader builds: the probe, the frame's plan, their text and every repr.
    conn = parse(spellings[0])
    learned_binding = _db.postgres_table_binding(conn, "public", "orders", learned())
    session = Stub()
    frame = _db._frame(session, learned_binding, None)
    probe = _db.probe_envelope(_db.postgres_table_binding(conn, "public", "orders"))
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
        for secret in (PASSWORD, USER, spellings[0], "pw_marker", "uzr_marker", "postgresql://", "sslmode"):
            assert secret.encode() not in blob, secret


# --- the probe -------------------------------------------------------------------


def test_the_probe_of_a_postgres_read_is_a_limit_of_zero_in_a_version_6_envelope():
    binding = _db.postgres_query_binding(parse(BASE), QUERY_TEXT)
    envelope = _db.probe_envelope(binding)
    assert envelope.format_version == 6
    plan = envelope.plan
    assert plan.WhichOneof("node") == "limit" and (plan.limit.n, plan.limit.offset) == (0, 0)
    child = plan.limit.child
    assert child.WhichOneof("node") == "scan" and list(child.scan.schema.fields) == []
    assert child.scan.source.binding == binding
    assert child.scan.source.binding.access.credential == parse(BASE).credential_name()
    assert pb.WirePlanEnvelope.FromString(envelope.SerializeToString()) == envelope


def test_the_probe_of_a_sqlite_read_stays_in_the_envelope_it_had():
    envelope = _db.probe_envelope(_db.table_binding("/data/shop.db", "orders"))
    assert envelope.format_version == FORMAT_VERSION == 4
    assert not envelope.plan.limit.child.scan.source.binding.HasField("access")


def test_the_scan_key_of_a_frame_names_the_credential_so_two_logins_are_two_scans():
    one = _db._frame(Stub(), _db.postgres_table_binding(parse(BASE + "?sslmode=require"), "public", "orders", learned()), None)
    two = _db._frame(
        Stub(),
        _db.postgres_table_binding(parse("postgresql://other:pw@db.example.com:5432/crm?sslmode=require"), "public", "orders", learned()),
        None,
    )
    assert list(one._sources) != list(two._sources)
    key = list(one._sources)[0]
    assert key == f"postgres://db.example.com:5432/crm table=public.orders#{TABLE_GOLDEN:016x}@" + parse(BASE).credential_name()
    assert one.columns == ["id", "name"]
    assert one._plan == _ops.scan(key, "database", (_ops.Field("id", "int64"), _ops.Field("name", "string")))


# --- the readers on a session that records its calls -----------------------------


class Column:
    def __init__(self, name, text="int64"):
        self.name, self.type, self.nullable = name, text, True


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


class Typed:
    """What pyarrow says of a type."""

    def __init__(self, text):
        self.text = text

    def __str__(self):
        return self.text


def columns(*names):
    return [Column(n, Typed("int64")) for n in names]


def probed(session, index):
    """The binding of the `index`th event, a probe."""
    kind, plan = session.events[index]
    assert kind == "plan"
    envelope = pb.WirePlanEnvelope.FromString(plan)
    assert envelope.format_version == 6
    return envelope.plan.limit.child.scan.source.binding


def test_the_login_is_sealed_as_a_password_credential_before_the_probe():
    session = Recording([columns("id", "total")])
    df = komira.read_sql_query(QUERY_TEXT, BASE + "?sslmode=require", session=session)
    assert [kind for kind, _ in session.events] == ["seal", "plan"]
    credential = session.events[0][1]
    assert credential._definition() == (9, APP_NAME_OF_MARKER, ((14, USER), (15, PASSWORD)))
    assert repr(credential) == f"_PasswordCredential('{APP_NAME_OF_MARKER}', user='{USER}', password=<set>)"
    assert PASSWORD not in repr(credential)
    binding = probed(session, 1)
    assert binding.kind_name == "komira.postgres.query" and binding.access.credential == APP_NAME_OF_MARKER
    assert df.columns == ["id", "total"]
    assert df.dtypes == {"id": "int64", "total": "int64"}
    scan = encode_plan(df._plan, df._sources).plan.scan.source.binding
    assert scan.kind_name == "komira.postgres.query" and scan.access.credential == APP_NAME_OF_MARKER
    assert wire_params(scan)[3][:3] == ("query", vocab.PARAM_STR, QUERY_TEXT)
    assert encode_plan(df._plan, df._sources).format_version == 6


def test_read_sql_table_reads_the_schema_public_by_default_and_the_names_as_written():
    session = Recording([columns("id"), columns("id", "total")])
    komira.read_sql_table("Orders", BASE, session=session)
    binding = probed(session, 1)
    assert binding.kind_name == "komira.postgres.table"
    assert [(p.key, p.s) for p in binding.params if p.key in ("schema", "table")] == [("schema", "public"), ("table", "Orders")]
    df = komira.read_sql_table("Orders", BASE, schema="Sales", columns=["total", "id"], session=session)
    binding = probed(session, 3)
    assert [(p.key, p.s) for p in binding.params if p.key in ("schema", "table")] == [("schema", "Sales"), ("table", "Orders")]
    assert df.columns == ["total", "id"]
    assert [kind for kind, _ in session.events] == ["seal", "plan", "seal", "plan"], session.events


def test_read_sql_reads_a_table_first_and_a_query_when_there_is_no_such_table():
    missing = KomiraError("DATABASE_TABLE_NOT_FOUND: describe postgres://db.example.com:5432/crm table=public.x", code="DATABASE_TABLE_NOT_FOUND", step="bind")
    session = Recording([columns("id")])
    df = komira.read_sql("orders", BASE, session=session)
    assert [kind for kind, _ in session.events] == ["seal", "plan"]
    assert probed(session, 1).kind_name == "komira.postgres.table" and df.columns == ["id"]

    session = Recording([missing, columns("n")])
    df = komira.read_sql("SELECT 1 AS n", BASE, session=session)
    assert [kind for kind, _ in session.events] == ["seal", "plan", "plan"]
    assert probed(session, 1).kind_name == "komira.postgres.table"
    assert probed(session, 2).kind_name == "komira.postgres.query"
    assert df.columns == ["n"]

    other = KomiraError("DATABASE_AUTH_FAILED: connect", code="DATABASE_AUTH_FAILED", step="bind")
    session = Recording([other])
    assert raised(lambda: komira.read_sql("orders", BASE, session=session)) is other
    assert [kind for kind, _ in session.events] == ["seal", "plan"]

    session = Recording([missing])
    refuses(
        lambda: komira.read_sql("SELECT 1", BASE, columns=["n"], session=session),
        UnsupportedOperation,
        "read_sql(columns=...) names a query, not a table: columns applies to a table name only; select the columns in the query",
    )
    assert [kind for kind, _ in session.events] == ["seal", "plan"]


def test_a_probe_that_fails_leaves_the_login_sealed_and_raises_the_engines_error():
    failure = CredentialsError("DATABASE_AUTH_FAILED: connect postgres://db.example.com:5432/crm credential=x", code="DATABASE_AUTH_FAILED", step="bind")
    session = Recording([failure])
    assert raised(lambda: komira.read_sql_query(QUERY_TEXT, BASE, session=session)) is failure
    assert [kind for kind, _ in session.events] == ["seal", "plan"]


def test_a_refused_string_or_argument_seals_nothing_and_probes_nothing():
    session = Recording([])
    for call in (
        lambda: komira.read_sql_query(QUERY_TEXT, "postgresql://db.example.com/crm", session=session),
        lambda: komira.read_sql_table("t", f"postgresql://{USER}@db.example.com/crm", session=session),
        lambda: komira.read_sql("t", BASE + "?sslmode=disable", session=session),
        lambda: komira.read_sql_query(QUERY_TEXT, BASE, params=[1], session=session),
        lambda: komira.read_sql_query(QUERY_TEXT, BASE, params=[], session=session),
        lambda: komira.read_sql("t", BASE, params=(1,), session=session),
        lambda: komira.read_sql_query(QUERY_TEXT, BASE, params={"a": 1}, session=session),
        lambda: komira.read_sql_query(QUERY_TEXT, BASE, index_col="id", session=session),
        lambda: komira.read_sql_table("t", BASE, schema=5, session=session),
        lambda: komira.read_sql_table("t", BASE, columns="id", session=session),
    ):
        e = raised(call)
        assert isinstance(e, (KomiraError, TypeError)), repr(e)
        assert PASSWORD not in str(e) and USER not in str(e), str(e)
    assert session.events == []


def test_params_are_refused_on_postgres_by_full_message():
    session = Recording([])
    for reader, call in (
        ("read_sql", lambda: komira.read_sql("t", BASE, params=[1], session=session)),
        ("read_sql_query", lambda: komira.read_sql_query("SELECT 1", BASE, params=[1], session=session)),
    ):
        refuses(
            call,
            UnsupportedOperation,
            f"{reader}(params=...) is not read on Postgres, which takes no parameters in a COPY: "
            "write the values into the query text",
        )
    assert session.events == []


def test_a_string_of_an_unread_server_is_refused_and_the_schema_of_sqlite_is_too():
    session = Recording([])
    for name, call in (
        ("read_sql", lambda c: komira.read_sql("t", c, session=session)),
        ("read_sql_query", lambda c: komira.read_sql_query("SELECT 1", c, session=session)),
        ("read_sql_table", lambda c: komira.read_sql_table("t", c, session=session)),
    ):
        refuses(
            lambda: call("mssql://app:pw@db.example.com/crm"),
            UnsupportedOperation,
            f"DATABASE_LOCATION_REFUSED: {name}(con=...) is a mssql URL, which komira does not read: "
            'pass con="sqlite:///<path>"',
            "DATABASE_LOCATION_REFUSED",
            "bind",
        )
    refuses(
        lambda: komira.read_sql_table("t", "sqlite:///a.db", schema="public", session=session),
        UnsupportedOperation,
        "read_sql_table(schema=...) is read on Postgres only; name the table without a schema",
    )
    assert session.events == []


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("postgres connection string: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
