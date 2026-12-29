"""The plan side of `komira.pl.read_database` and `read_database_uri`
(komira/pl/_database.py, komira/_db.py) with no libkomira. Checked:

- a query binding with `partition_on` carries the partition as typed params
  (`partition_column`, `partition_num`, and `partition_lo` and
  `partition_hi` with `partition_range`), sorted by key, and its fingerprint
  equals the values the engine computes of the same params
  (src/db_source_sqlite/tests/test_sqlite_scan_partition.mojo);
- a query binding without a partition is the binding `read_sql_query` makes:
  no partition param, the same fingerprint;
- the probe of a partitioned read carries the partition, so the engine checks
  the column when the reader is called;
- a refused connection string names the polars argument (`connection` or
  `uri`) and its spelling, never `con`;
- a frame over the binding is a `LazyFrame` with the learned columns, a scan
  key of the read's identity, and a plan that encodes with the binding as the
  scan's source;
- a Postgres query binding with `partition_on` carries the same typed params
  beside the location's, and the login's name as its access and nothing of
  the password; a frame over it has the login's name in its scan key, so two
  logins to one database are two reads;
- a refused Postgres string names the polars argument and its spelling.

    test_read_database_plan.py
"""

import sys

from komira import _db
from komira._errors import UnsupportedOperation
from komira._plan import encode_plan
from komira._plan._wire import arrow_id, field, vocab
from komira.pl import LazyFrame
from komira.pl import _database

QUERY = "SELECT id FROM orders"
PARTITION_GOLDEN = 14423190457570933521
PARTITION_RANGE_GOLDEN = 9061114438605739132


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def wire_params(binding):
    return [(p.key, p.tag, p.s, p.i) for p in binding.params]


class Stub:
    """A session that is never run."""


def test_a_partitioned_query_binding_holds_the_partition_as_typed_params():
    binding = _db.query_binding("/data/shop.db", QUERY, partition=_db.Partition("id", 4))
    assert wire_params(binding) == [
        ("partition_column", vocab.PARAM_STR, "id", 0),
        ("partition_num", vocab.PARAM_I64, "", 4),
        ("path", vocab.PARAM_STR, "/data/shop.db", 0),
        ("query", vocab.PARAM_STR, QUERY, 0),
    ]
    assert binding.fingerprint == PARTITION_GOLDEN and binding.structural_id == PARTITION_GOLDEN
    ranged = _db.query_binding("/data/shop.db", QUERY, partition=_db.Partition("id", 4, (0, 999)))
    assert wire_params(ranged) == [
        ("partition_column", vocab.PARAM_STR, "id", 0),
        ("partition_hi", vocab.PARAM_I64, "", 999),
        ("partition_lo", vocab.PARAM_I64, "", 0),
        ("partition_num", vocab.PARAM_I64, "", 4),
        ("path", vocab.PARAM_STR, "/data/shop.db", 0),
        ("query", vocab.PARAM_STR, QUERY, 0),
    ]
    assert ranged.fingerprint == PARTITION_RANGE_GOLDEN
    assert ranged.name == binding.name == "sqlite:/data/shop.db query"


def test_a_query_binding_without_a_partition_is_the_binding_of_read_sql_query():
    plain = _db.query_binding("/data/shop.db", QUERY)
    assert [p.key for p in plain.params] == ["path", "query"]
    assert plain == _db.query_binding("/data/shop.db", QUERY, (), (), None)
    assert plain.fingerprint != PARTITION_GOLDEN


def test_the_probe_of_a_partitioned_read_carries_the_partition():
    binding = _db.query_binding("/data/shop.db", QUERY, partition=_db.Partition("id", 2, (-5, 5)))
    envelope = _db.probe_envelope(binding)
    assert envelope.plan.limit.n == 0
    got = envelope.plan.limit.child.scan.source.binding
    assert got == binding
    assert {p.key for p in got.params} >= {"partition_column", "partition_num", "partition_lo", "partition_hi"}


def test_a_refused_connection_string_names_the_polars_argument():
    for reader, arg in (("read_database", "connection"), ("read_database_uri", "uri")):
        spelling = f'pass {arg}="sqlite:///<path>"'
        e = raised(lambda: _db.parse_sqlite_connection("duckdb:///shop.duckdb", reader, arg))
        assert type(e) is UnsupportedOperation, repr(e)
        assert str(e) == f"DATABASE_LOCATION_REFUSED: {reader}({arg}=...) is a duckdb URL, which komira does not read: {spelling}"
        assert (e.code, e.step) == ("DATABASE_LOCATION_REFUSED", "bind")
        e = raised(lambda: _db.parse_sqlite_connection(object(), reader, arg))
        assert type(e) is UnsupportedOperation, repr(e)
        assert str(e) == f"{reader}({arg}=<object>) reads through komira's own driver: {spelling}"
    # The pandas readers keep their argument.
    e = raised(lambda: _db.parse_sqlite_connection("duckdb:///shop.duckdb", "read_sql"))
    assert str(e) == (
        "DATABASE_LOCATION_REFUSED: read_sql(con=...) is a duckdb URL, which komira does not read: "
        'pass con="sqlite:///<path>"'
    )


def test_a_lazy_frame_over_the_binding_has_the_learned_columns_and_a_scan_key_of_its_identity():
    learned = [field("id", arrow_id("int64"), True), field("kind", arrow_id("string"), True)]
    binding = _db.query_binding("/data/shop.db", QUERY, (), learned, _db.Partition("id", 4))
    session = Stub()
    lf = _database._lazy_frame(session, binding)
    assert type(lf) is LazyFrame
    assert lf.columns == ["id", "kind"]
    key = "sqlite:/data/shop.db query#" + "%016x" % PARTITION_GOLDEN
    assert list(lf._sources) == [key]
    assert lf._session is session
    encoded = encode_plan(lf._plan, lf._sources)
    scan = encoded.plan.scan
    assert scan.source.WhichOneof("payload") == "binding"
    assert scan.source.binding == binding
    assert [f.name for f in encoded.plan.output_schema.fields] == ["id", "kind"]


def _pg(user="app", password="secret"):
    return _db.PostgresConnection(
        host="db.example.com", port=5432, database="crm", user=user, password=password, tls="verify-full"
    )


def test_a_partitioned_postgres_query_binding_holds_the_partition_beside_the_location():
    binding = _db.postgres_query_binding(_pg(), QUERY, partition=_db.Partition("id", 4, (0, 99)))
    assert wire_params(binding) == [
        ("database", vocab.PARAM_STR, "crm", 0),
        ("host", vocab.PARAM_STR, "db.example.com", 0),
        ("partition_column", vocab.PARAM_STR, "id", 0),
        ("partition_hi", vocab.PARAM_I64, "", 99),
        ("partition_lo", vocab.PARAM_I64, "", 0),
        ("partition_num", vocab.PARAM_I64, "", 4),
        ("port", vocab.PARAM_I64, "", 5432),
        ("query", vocab.PARAM_STR, QUERY, 0),
        ("tls", vocab.PARAM_STR, "verify-full", 0),
    ]
    assert binding.name == "postgres://db.example.com:5432/crm query"
    assert binding.access.credential == _pg().credential_name()
    assert b"secret" not in binding.SerializeToString()
    plain = _db.postgres_query_binding(_pg(), QUERY)
    assert [p.key for p in plain.params] == ["database", "host", "port", "query", "tls"]
    assert plain.fingerprint != binding.fingerprint


def test_a_frame_over_a_postgres_binding_holds_the_logins_name_in_its_scan_key():
    learned = [field("id", arrow_id("int64"), True)]
    binding = _db.postgres_query_binding(_pg(), QUERY, learned, partition=_db.Partition("id", 2))
    lf = _database._lazy_frame(Stub(), binding)
    key = "postgres://db.example.com:5432/crm query#%016x@%s" % (binding.fingerprint, _pg().credential_name())
    assert list(lf._sources) == [key]
    other = _db.postgres_query_binding(_pg(user="reporting"), QUERY, learned, partition=_db.Partition("id", 2))
    assert other.fingerprint == binding.fingerprint
    assert list(_database._lazy_frame(Stub(), other)._sources) != [key]


def test_a_refused_postgres_string_names_the_polars_argument():
    for reader, arg in (("read_database", "connection"), ("read_database_uri", "uri")):
        e = raised(lambda: _db.parse_postgres_connection("postgresql://app:secret@db.example.com/", reader, arg))
        assert type(e) is UnsupportedOperation, repr(e)
        assert str(e) == (
            f"DATABASE_LOCATION_REFUSED: {reader}({arg}=...) names no database: "
            f'pass {arg}="postgresql://<user>:<password>@<host>[:<port>]/<database>"'
        )


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("read_database plan: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
