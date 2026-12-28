"""`komira.read_sql`, `read_sql_query` and `read_sql_table`, and
`komira.pl.read_database` and `read_database_uri`, on a `mysql:` string, on the
real libkomira against a loopback stand-in of a MySQL server (mysql_fakes.py:
the v10 greeting, TLS with http_core's committed leaf certificate verified
against http_core's root, `caching_sha2_password` checked against the password,
`COM_QUERY`, `COM_STMT_PREPARE`, on 127.0.0.1 port 0). Checked:

- a table is read over TLS with every column type of the type table (a
  BIGINT, a VARCHAR, a DECIMAL, a TINYINT(1), an unsigned INT, a DATE, a
  DATETIME and a TIMESTAMP): the schema, the rows, a DECIMAL as float64 by
  default and as a decimal with `coerce_float=False`, the polars readers
  keeping the decimal;
- the statements each connection sends, in order: the probe sends the session
  setup, the table's two metadata selects and `COM_QUIT`, and a query's
  `COM_STMT_PREPARE` with no `COM_QUERY` of the query's text; the read opens a
  read-only consistent snapshot, reads, and commits;
- `columns` as the frame's selection, a filter and `head` pushed into the
  remote `SELECT`, `read_sql` as a table first and a query when there is no
  such table;
- the failures, each by full message: a wrong password
  (`DATABASE_AUTH_FAILED`, a `CredentialsError`, with none of the server's
  text), a server that offers no TLS (`DATABASE_TLS_REQUIRED`), a certificate
  that does not verify (`DATABASE_TLS_VERIFY_FAILED`), a server that asks for
  `mysql_native_password` (`DATABASE_AUTH_METHOD_UNSUPPORTED`), a MyISAM table
  (`DATABASE_SNAPSHOT_UNAVAILABLE`, an `UnsupportedOperation`), a JSON column
  (`DATABASE_TYPE_UNSUPPORTED`), a missing table, and `partition_on`, refused
  before any connection;
- redaction: with a marker password, no message of a failing read, no log
  record of the `komira` logger at DEBUG, no `repr` of the frame, no SQL text
  the server received and no byte of the frame's plan holds the marker, the
  user or the connection string.

The test is outside the `run/` family because it needs the certificates as
data (python/tests/BUCK, `read_mysql_test`).

    test_read_mysql.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`; `<dir>/leaf_cert.pem`,
`<dir>/leaf_key.pem` and `<dir>/root_ca.pem` are http_core's TLS fixtures, and
`<dir>/other_root.pem` is its smoke certificate, a certificate that is not the
leaf's root (`--runtime-dir`, which the rule passes, is not read). The library
verifies the server's chain against the system roots, which its TLS reads from
`SSL_CERT_FILE`: the test points it at `root_ca.pem`, or at `other_root.pem` for
the certificate that must not verify.
"""

import contextlib
import datetime
import logging
import os
import sys
from decimal import Decimal

import komira
import komira.pl as kpl
from komira import _native
from mysql_fakes import COMMIT, ISOLATION, SESSION, START, FakeMysql

USER = "uzr_marker"
PASSWORD = "pw_marker_8f3a"
WRONG = "wrong_marker_51c9"
DATABASE = "crm"

UTC = datetime.timezone.utc
ORDERS_COLUMNS = [
    ("id", "bigint", "bigint", 19, 0, None),
    ("name", "varchar", "varchar(32)", None, None, "utf8mb4_0900_ai_ci"),
    ("price", "decimal", "decimal(10,2)", 10, 2, None),
    ("paid", "tinyint", "tinyint(1)", 3, 0, None),
    ("qty", "int", "int unsigned", 10, 0, None),
    ("day", "date", "date", None, None, None),
    ("made", "datetime", "datetime", None, None, None),
    ("seen", "timestamp", "timestamp", None, None, None),
]
ORDERS_ROWS = [
    (1, "ann", Decimal("2.50"), 1, 7, datetime.date(2026, 1, 2), datetime.datetime(2026, 1, 2, 3, 4, 5, 250000), datetime.datetime(2026, 1, 2, 3, 4, 5)),
    (2, "bob", Decimal("3.25"), 0, 4294967295, datetime.date(2026, 12, 31), datetime.datetime(2026, 12, 31, 23, 59, 59), datetime.datetime(2026, 12, 31, 23, 59, 59)),
    (3, None, None, None, None, None, None, None),
]
ORDERS = ("InnoDB", ORDERS_COLUMNS, ORDERS_ROWS)
ROWS = [
    {
        "id": 1, "name": "ann", "price": 2.5, "paid": True, "qty": 7, "day": datetime.date(2026, 1, 2),
        "made": datetime.datetime(2026, 1, 2, 3, 4, 5, 250000), "seen": datetime.datetime(2026, 1, 2, 3, 4, 5, tzinfo=UTC),
    },
    {
        "id": 2, "name": "bob", "price": 3.25, "paid": False, "qty": 4294967295, "day": datetime.date(2026, 12, 31),
        "made": datetime.datetime(2026, 12, 31, 23, 59, 59), "seen": datetime.datetime(2026, 12, 31, 23, 59, 59, tzinfo=UTC),
    },
    {"id": 3, "name": None, "price": None, "paid": None, "qty": None, "day": None, "made": None, "seen": None},
]
DTYPES = {
    "id": "int64", "name": "string", "price": "float64", "paid": "bool", "qty": "uint32",
    "day": "date32", "made": "timestamp_us", "seen": "timestamp_us",
}
ALL_COLUMNS = "`id`, `name`, `price`, `paid`, `qty`, `day`, `made`, `seen`"

QUERY = "SELECT id, name FROM orders ORDER BY id"
QUERIES = {QUERY: (ORDERS_COLUMNS[:2], [(1, "ann"), (2, "bob"), (3, None)])}
PRICES = "SELECT id, price FROM orders ORDER BY id"
QUERIES[PRICES] = (
    [ORDERS_COLUMNS[0], ORDERS_COLUMNS[2]],
    [(1, Decimal("2.50")), (2, Decimal("3.25")), (3, None)],
)
TABLES = {
    "orders": ORDERS,
    "isam": ("MyISAM", [("id", "int", "int", 10, 0, None)], []),
    "docs": ("InnoDB", [("doc", "json", "json", None, None, None)], []),
}

CERT = [""]


class Records(logging.Handler):
    def __init__(self):
        super().__init__(logging.DEBUG)
        self.lines = []

    def emit(self, record):
        self.lines.append(self.format(record))


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def rows_of(df, key="id"):
    return sorted(df.materialize().to_arrow().to_pylist(), key=lambda r: r[key])


def lazy_rows_of(lf, key="id"):
    return sorted(lf.collect().to_arrow().to_pylist(), key=lambda r: r[key])


def trust(name):
    os.environ["SSL_CERT_FILE"] = os.path.join(CERT[0], name)


@contextlib.contextmanager
def served(password=PASSWORD, tls=True, auth="fast", root="root_ca.pem"):
    trust(root)
    certificate = (os.path.join(CERT[0], "leaf_cert.pem"), os.path.join(CERT[0], "leaf_key.pem"))
    with FakeMysql(
        USER, password, DATABASE, tables=TABLES, queries=QUERIES, certificate=certificate if tls else None, auth=auth
    ) as fake, komira.Session() as session:
        yield fake, session
        assert fake.errors == [], fake.errors


def con(fake, password=PASSWORD, user=USER, database=DATABASE):
    return f"mysql://{user}:{password}@127.0.0.1:{fake.port}/{database}"


def credential_of(fake):
    return komira._db.parse_mysql_connection(con(fake), "read_sql").credential_name()


def location(fake):
    return f"mysql://127.0.0.1:{fake.port}/{DATABASE}"


def meta(table):
    quoted = table.replace("'", "''")
    return (
        "SELECT TABLE_NAME, TABLE_TYPE, ENGINE FROM information_schema.TABLES "
        f"WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '{quoted}'",
        "SELECT COLUMN_NAME, DATA_TYPE, COLUMN_TYPE, NUMERIC_PRECISION, NUMERIC_SCALE, COLLATION_NAME "
        f"FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '{quoted}' "
        "ORDER BY ORDINAL_POSITION",
    )


def queried(texts):
    return [("query", t) for t in texts]


def selects(fake, connection):
    """The `SELECT` of rows a connection sent: the ones of backticked columns."""
    return [t for t in fake.queries_of(connection) if t.startswith("SELECT `")]


# ---- the rows -------------------------------------------------------------------


def test_read_sql_table_reads_every_type_over_tls_and_the_statements_are_the_documented_ones():
    with served() as (fake, s):
        df = komira.read_sql_table("orders", con(fake), session=s)
        assert df.columns == list(DTYPES), df.columns
        assert df.dtypes == DTYPES, df.dtypes
        assert fake.commands(0) == queried([SESSION, *meta("orders")]) + [("quit", "")], fake.commands(0)
        assert rows_of(df) == ROWS
        assert len(fake.log) == 2, fake.log
        assert fake.commands(1) == queried(
            [SESSION, ISOLATION, START, *meta("orders"), f"SELECT {ALL_COLUMNS} FROM `orders`", COMMIT]
        ) + [("quit", "")], fake.commands(1)
        assert fake.auth_failures == 0


def test_a_decimal_is_float64_by_default_and_a_decimal_with_coerce_float_false():
    with served() as (fake, s):
        by_default = komira.read_sql_table("orders", con(fake), session=s, columns=["id", "price"])
        assert by_default.dtypes == {"id": "int64", "price": "float64"}, by_default.dtypes
        assert rows_of(by_default) == [{"id": 1, "price": 2.5}, {"id": 2, "price": 3.25}, {"id": 3, "price": None}]
        exact = komira.read_sql_table("orders", con(fake), session=s, columns=["id", "price"], coerce_float=False)
        assert exact.dtypes == {"id": "int64", "price": "decimal128"}, exact.dtypes
        assert rows_of(exact) == [
            {"id": 1, "price": Decimal("2.50")},
            {"id": 2, "price": Decimal("3.25")},
            {"id": 3, "price": None},
        ]
        queried_price = komira.read_sql_query(PRICES, con(fake), session=s, coerce_float=False)
        assert queried_price.dtypes == {"id": "int64", "price": "decimal128"}, queried_price.dtypes
        assert komira.read_sql_query(PRICES, con(fake), session=s).dtypes["price"] == "float64"


def test_read_sql_query_probes_with_a_prepare_alone_and_reads_in_a_snapshot():
    with served() as (fake, s):
        df = komira.read_sql_query(QUERY, con(fake), session=s)
        assert df.columns == ["id", "name"], df.columns
        assert df.dtypes == {"id": "int64", "name": "string"}, df.dtypes
        assert fake.commands(0) == [("query", SESSION), ("prepare", QUERY), ("close", ""), ("quit", "")], fake.commands(0)
        assert rows_of(df) == [{"id": 1, "name": "ann"}, {"id": 2, "name": "bob"}, {"id": 3, "name": None}]
        assert fake.commands(1) == queried([SESSION, ISOLATION, START, QUERY, COMMIT]) + [("quit", "")], fake.commands(1)


def test_read_sql_reads_a_table_first_and_a_query_when_there_is_no_such_table():
    with served() as (fake, s):
        assert rows_of(komira.read_sql("orders", con(fake), session=s)) == ROWS
        before = len(fake.log)
        df = komira.read_sql(QUERY, con(fake), session=s)
        assert df.columns == ["id", "name"], df.columns
        assert fake.queries_of(before)[:2] == [SESSION, meta(QUERY)[0]], fake.commands(before)
        assert ("prepare", QUERY) in fake.commands(before + 1), fake.commands(before + 1)
        assert rows_of(df)[0] == {"id": 1, "name": "ann"}


def test_read_sql_table_columns_are_the_frames_own_selection_in_the_order_given():
    with served() as (fake, s):
        df = komira.read_sql_table("orders", con(fake), columns=["price", "id"], session=s)
        assert df.columns == ["price", "id"], df.columns
        got = sorted(df.materialize().to_arrow().to_pylist(), key=lambda r: r["id"])
        assert got == [{"price": 2.5, "id": 1}, {"price": 3.25, "id": 2}, {"price": None, "id": 3}], got
        # The scan reads only the selected columns, in the table's order (the
        # optimizer pushes a scan's projection in schema order); the frame's
        # own order is the selection's, as asserted above.
        assert selects(fake, len(fake.log) - 1) == ["SELECT `id`, `price` FROM `orders`"], fake.log[-1]


def test_a_filter_and_head_are_pushed_into_the_remote_select():
    with served() as (fake, s):
        table = komira.read_sql_table("orders", con(fake), session=s, columns=["id", "name"])
        filtered = table[table["id"] > 1]
        filtered.materialize()
        (text,) = selects(fake, len(fake.log) - 1)
        head, _, where = text.partition(" WHERE ")
        assert head == "SELECT `id`, `name` FROM `orders`" and "`id`" in where and where.endswith("1"), text
        komira.read_sql_table("orders", con(fake), session=s, columns=["id"]).head(2).materialize()
        (text,) = selects(fake, len(fake.log) - 1)
        assert text == "SELECT `id` FROM `orders` LIMIT 2", text


def test_the_polars_readers_read_a_query_and_keep_a_decimal():
    with served() as (fake, s):
        lf = kpl.read_database(PRICES, con(fake), session=s)
        assert lf.columns == ["id", "price"], lf.columns
        want = [{"id": 1, "price": Decimal("2.50")}, {"id": 2, "price": Decimal("3.25")}, {"id": 3, "price": None}]
        assert lazy_rows_of(lf) == want
        assert lazy_rows_of(kpl.read_database_uri(PRICES, con(fake), session=s)) == want
        assert fake.commands(1)[3] == ("query", PRICES), fake.commands(1)


def test_partition_on_is_refused_before_any_connection():
    with served() as (fake, s):
        e = raised(lambda: kpl.read_database_uri(QUERY, con(fake), partition_on="id", partition_num=2, session=s))
        assert type(e) is komira.UnsupportedOperation, repr(e)
        assert (e.code, e.step) == ("DATABASE_PARTITION_UNSUPPORTED", "bind"), (e.code, e.step)
        assert str(e) == (
            "DATABASE_PARTITION_UNSUPPORTED: read_database_uri(partition_on=...) is not read on MySQL, which "
            "cannot share one snapshot between connections: read the query without partition_on"
        ), str(e)
        assert fake.log == [], fake.log


# ---- the failures ---------------------------------------------------------------


def test_a_table_that_is_not_there_raises_at_the_reader():
    with served() as (fake, s):
        e = raised(lambda: komira.read_sql_table("nothing", con(fake), session=s))
        assert isinstance(e, komira.KomiraError) and e.code == "DATABASE_TABLE_NOT_FOUND" and e.step == "bind", repr(e)
        assert str(e) == f"bind: DATABASE_TABLE_NOT_FOUND: describe {location(fake)} table=nothing", str(e)


def test_a_wrong_password_raises_the_auth_failure_without_the_servers_text():
    with served() as (fake, s):
        e = raised(lambda: komira.read_sql_table("orders", con(fake, password=WRONG), session=s))
        assert type(e) is komira.CredentialsError, repr(e)
        assert (e.code, e.step) == ("DATABASE_AUTH_FAILED", "bind"), (e.code, e.step)
        assert str(e) == (
            f"bind: DATABASE_AUTH_FAILED: connect {location(fake)} at=auth error=1045 sqlstate=28000 "
            f"credential={credential_of(fake)}"
        ), str(e)
        assert fake.auth_failures == 1, fake.auth_failures
        for secret in (WRONG, PASSWORD, USER, "Access denied"):
            assert secret not in str(e), str(e)


def test_a_server_that_offers_no_tls_is_refused_by_name():
    with served(tls=False) as (fake, s):
        e = raised(lambda: komira.read_sql_table("orders", con(fake), session=s))
        assert type(e) is komira.StorageError, repr(e)
        assert (e.code, e.step) == ("DATABASE_TLS_REQUIRED", "bind"), (e.code, e.step)
        assert str(e) == f"bind: DATABASE_TLS_REQUIRED: connect {location(fake)} at=greeting tls=verify-full", str(e)
        for secret in (PASSWORD, USER):
            assert secret not in str(e), str(e)


def test_a_certificate_that_does_not_verify_is_refused_by_name():
    with served(root="other_root.pem") as (fake, s):
        e = raised(lambda: komira.read_sql_table("orders", con(fake), session=s))
        assert type(e) is komira.StorageError, repr(e)
        assert (e.code, e.step) == ("DATABASE_TLS_VERIFY_FAILED", "bind"), (e.code, e.step)
        assert str(e) == f"bind: DATABASE_TLS_VERIFY_FAILED: connect {location(fake)} at=tls tls=verify-full", str(e)
        assert fake.auth_failures == 0


def test_a_server_that_asks_for_mysql_native_password_is_refused_by_name():
    with served(auth="native") as (fake, s):
        e = raised(lambda: komira.read_sql_query(QUERY, con(fake), session=s))
        assert type(e) is komira.CredentialsError, repr(e)
        assert (e.code, e.step) == ("DATABASE_AUTH_METHOD_UNSUPPORTED", "bind"), (e.code, e.step)
        assert str(e) == (
            f"bind: DATABASE_AUTH_METHOD_UNSUPPORTED: connect {location(fake)} at=auth "
            f"method=mysql_native_password credential={credential_of(fake)}"
        ), str(e)
        assert PASSWORD not in str(e) and USER not in str(e), str(e)


def test_a_myisam_table_is_refused_because_it_gives_no_snapshot():
    with served() as (fake, s):
        e = raised(lambda: komira.read_sql_table("isam", con(fake), session=s))
        assert type(e) is komira.UnsupportedOperation, repr(e)
        assert (e.code, e.step) == ("DATABASE_SNAPSHOT_UNAVAILABLE", "bind"), (e.code, e.step)
        assert str(e) == (
            f"bind: DATABASE_SNAPSHOT_UNAVAILABLE: describe {location(fake)} table=isam engine=MyISAM: a table of "
            "this storage engine gives no consistent snapshot, which a read needs; komira reads InnoDB tables and views"
        ), str(e)


def test_a_json_column_is_refused_by_name():
    with served() as (fake, s):
        e = raised(lambda: komira.read_sql_table("docs", con(fake), session=s))
        assert type(e) is komira.UnsupportedOperation, repr(e)
        assert (e.code, e.step) == ("DATABASE_TYPE_UNSUPPORTED", "bind"), (e.code, e.step)
        assert str(e) == (
            f"bind: DATABASE_TYPE_UNSUPPORTED: describe {location(fake)} table=docs column=doc: "
            "MySQL type json, which komira does not read"
        ), str(e)


def state_of(obj):
    """Every attribute `obj` holds: its slots, through every class it derives from."""
    names = [n for cls in type(obj).__mro__ for n in getattr(cls, "__slots__", ())]
    return {n: getattr(obj, n, None) for n in names}


def test_no_marker_is_in_a_message_a_log_a_repr_or_a_plan():
    logger = logging.getLogger("komira")
    handler = Records()
    logger.addHandler(handler)
    level = logger.level
    logger.setLevel(logging.DEBUG)
    messages = []
    try:
        with served() as (fake, s):
            string = con(fake)
            df = komira.read_sql_table("orders", string, session=s)
            assert rows_of(df) == ROWS
            messages.append(repr(df))
            messages.append(str(state_of(df)))
            from komira._plan import encode_plan

            messages.append(encode_plan(df._plan, df._sources).SerializeToString().decode("latin-1"))
            lf = kpl.read_database(QUERY, string, session=s)
            lazy_rows_of(lf)
            messages.append(repr(lf))
            messages.append(str(state_of(lf)))
            for call in (
                lambda: komira.read_sql_table("orders", con(fake, password=WRONG), session=s),
                lambda: komira.read_sql_table("nothing", string, session=s),
                lambda: komira.read_sql_query("SELECT broken", string, session=s),
                lambda: komira.read_sql_table("isam", string, session=s),
                lambda: komira.read_sql_table("orders", string, schema="nowhere", session=s),
                lambda: komira.read_sql_query(QUERY, string, params=[PASSWORD], session=s),
            ):
                messages.append(str(raised(call)))
            messages.extend(fake.all_texts())
    finally:
        logger.removeHandler(handler)
        logger.setLevel(level)
    for text in messages + handler.lines:
        for secret in (PASSWORD, WRONG, USER, string, f"{USER}:"):
            assert secret not in text, text


TESTS = [
    test_read_sql_table_reads_every_type_over_tls_and_the_statements_are_the_documented_ones,
    test_a_decimal_is_float64_by_default_and_a_decimal_with_coerce_float_false,
    test_read_sql_query_probes_with_a_prepare_alone_and_reads_in_a_snapshot,
    test_read_sql_reads_a_table_first_and_a_query_when_there_is_no_such_table,
    test_read_sql_table_columns_are_the_frames_own_selection_in_the_order_given,
    test_a_filter_and_head_are_pushed_into_the_remote_select,
    test_the_polars_readers_read_a_query_and_keep_a_decimal,
    test_partition_on_is_refused_before_any_connection,
    test_a_table_that_is_not_there_raises_at_the_reader,
    test_a_wrong_password_raises_the_auth_failure_without_the_servers_text,
    test_a_server_that_offers_no_tls_is_refused_by_name,
    test_a_certificate_that_does_not_verify_is_refused_by_name,
    test_a_server_that_asks_for_mysql_native_password_is_refused_by_name,
    test_a_myisam_table_is_refused_because_it_gives_no_snapshot,
    test_a_json_column_is_refused_by_name,
    test_no_marker_is_in_a_message_a_log_a_repr_or_a_plan,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    CERT[0] = lib_dir
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 1015, komira.abi_version()
    for test in TESTS:
        test()
        print("ok", test.__name__)
    print("read_mysql: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
