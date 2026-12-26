"""`komira.read_parquet`, `komira.pl.scan_parquet` and the CSV and JSON readers
over a `komira.files` source, on the real libkomira (ABI 1.15), against the
loopback stand-ins of S3 and Azure Blob (objectstore_fakes.py), which check
every request's signature or SAS:

- `read_parquet` of an `s3://` object, of an `s3://` glob and of `az://`
  blobs (a Shared Key and a SAS) reads the rows of the objects; `scan_parquet`
  of an `s3://` source runs a filter and a projection; a local source reads
  through the same bind and equals the path read;
- the plan bytes of a frame over an `s3://` source (`DataFrame._plan_bytes`,
  `LazyFrame._encode`) hold the bound name `#frame-source-<n>` and none of the
  secret, the key id, the credential's name, the endpoint or the bucket; the
  engine's `explain` text holds the object key and none of the secret, key id,
  credential name or endpoint (it names the bucket the session holds under the
  bound name); no request the store got carries a secret;
- each read binds a new name, so two reads of one location concat into one
  frame whose sources do not collide;
- the last seal of a credential name wins: a frame read with a name whose
  value was sealed again with another value reads with the new one;
- a wrong secret is refused at bind by the store, with a message that holds
  neither the secret nor the key id, and the name's credential read again with
  the right one works;
- a CSV or JSON reader (`read_csv`, `read_json`, `scan_csv`, `scan_ndjson`)
  reads a local `komira.files` source as the path, and refuses before any
  library call, each with its exact message naming what is missing, an object
  store's (`BIND_SOURCE_UNSUPPORTED`: no reader of CSV or JSON objects in an
  object store yet; the store got no request), an `https://` one
  (`STORAGE_URL_REFUSED`: no https source yet) and one of a scheme no store
  reads (`STORAGE_URL_REFUSED`);
- an `https://` source is `UnsupportedOperation` (`STORAGE_URL_REFUSED`) at
  bind, and a string URL passed to a reader keeps that refusal;
- `scan_parquet` of a source takes `hive_partitioning=None` only.

    test_frame_files_source.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import contextlib
import io
import os
import sys
import tempfile

import pyarrow as pa
import pyarrow.parquet as pq
from objectstore_fakes import FakeAzure, FakeS3

import komira
import komira.pl as kpl
from komira import (
    AwsKeys,
    AzureKey,
    AzureSas,
    KomiraError,
    UnsupportedOperation,
    _native,
    files,
)

KEY_ID = "AKIDEXAMPLE"
SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
OTHER = "not-the-secret-0123456789"
REGION = "eu-west-1"
BUCKET = "warehouse-bkt"
CRED = "etl-cred-name"
AZURE_KEY = "a29taXJhLWZha2UtYXp1cmUta2V5LWJ5dGVz"
SAS = "sv=2024-08-04&sr=c&sp=rl&sig=c2lnbmF0dXJl"
SECRETS = (SECRET, OTHER, AZURE_KEY, "c2lnbmF0dXJl", KEY_ID)

BAD_SOURCE = (
    "BIND_SOURCE_UNSUPPORTED: {0} was given a files source of 's3://', and the engine does not read {1} "
    "objects from an object store yet: that needs an object-store reader of CSV and JSON objects, which "
    "is not built. Parquet objects of an object store are read by read_parquet and scan_parquet, and a "
    "local {1} file by a files source of its path"
)

URL_SOURCE = (
    "STORAGE_URL_REFUSED: {0} was given a files source of '{2}://', which this library does not read: {3}. "
    "A local {1} file is read by a files source of its path"
)

TEXT_READERS = (
    ("read_csv", "CSV", lambda source, s: komira.read_csv(source, session=s)),
    ("read_json", "JSON", lambda source, s: komira.read_json(source, lines=True, session=s)),
    ("scan_csv", "CSV", lambda source, s: kpl.scan_csv(source, session=s)),
    ("scan_ndjson", "JSON", lambda source, s: kpl.scan_ndjson(source, session=s)),
)


def parquet(rows):
    """The bytes of a Parquet file of `rows` [(id, city)]."""
    out = io.BytesIO()
    pq.write_table(pa.table({"id": pa.array([r[0] for r in rows], pa.int64()), "city": [r[1] for r in rows]}), out)
    return out.getvalue()


PART_0 = parquet([(1, "Oslo"), (2, "Lima")])
PART_1 = parquet([(3, "Pune")])
ROWS_0 = [{"id": 1, "city": "Oslo"}, {"id": 2, "city": "Lima"}]
ROWS_ALL = ROWS_0 + [{"id": 3, "city": "Pune"}]


def rows(frame):
    """The rows of a komira or komira.pl frame, sorted by id."""
    result = frame.materialize() if isinstance(frame, komira.DataFrame) else frame.collect()
    return sorted(result.to_arrow().to_pylist(), key=lambda r: r["id"])


def plan_of(frame):
    return frame._plan_bytes() if isinstance(frame, komira.DataFrame) else frame._encode()


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def expect(call, cls, message):
    e = raised(call)
    assert type(e) is cls, repr(e)
    assert str(e) == message, str(e)
    return e


def s3_fake():
    fake = FakeS3(KEY_ID, SECRET, REGION)
    fake.put(BUCKET, "orders/part-0.parquet", PART_0)
    fake.put(BUCKET, "orders/part-1.parquet", PART_1)
    return fake


def s3(fake, location, *, secret=SECRET, **settings):
    settings.setdefault("endpoint", fake.endpoint)
    settings.setdefault("region", REGION)
    return files(location, credential=AwsKeys(CRED, key_id=KEY_ID, secret=secret), **settings)


def no_secret_on_the_wire(fake):
    assert fake.requests, "the store got no request"
    for req in fake.requests:
        for secret in SECRETS:
            if secret != KEY_ID:  # the key id names the signer in the Authorization header
                assert secret not in req.head, req.head


def holds_nothing_of(text, fake, *, bucket=True):
    """`text` (bytes or str) names no secret, key id, credential name, endpoint or bucket
    (`bucket=False`: the bucket may appear, as in the engine's text of a plan, which
    names the store the session holds under the bound name)."""
    data = text if isinstance(text, bytes) else text.encode()
    port = fake.endpoint.rsplit(":", 1)[1]
    for word in (*SECRETS, CRED, *((BUCKET,) if bucket else ()), "127.0.0.1", port, fake.endpoint):
        assert word.encode() not in data, (word, data)


@contextlib.contextmanager
def scratch():
    with tempfile.TemporaryDirectory() as d:
        yield os.path.realpath(d)


# ---- Parquet over an object store -----------------------------------------------


def test_read_parquet_of_an_s3_object_equals_the_rows_written():
    with s3_fake() as fake, komira.Session() as s:
        df = komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-0.parquet"), session=s)
        assert df.columns == ["id", "city"], df.columns
        assert rows(df) == ROWS_0, rows(df)
        assert fake.refusals == [], fake.refusals
        for req in fake.requests:
            auth = req.headers["authorization"]
            assert auth.startswith("AWS4-HMAC-SHA256 Credential=" + KEY_ID + "/"), auth
        no_secret_on_the_wire(fake)


def test_read_parquet_of_an_s3_glob_reads_every_match():
    with s3_fake() as fake, komira.Session() as s:
        df = komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/*.parquet"), session=s)
        assert rows(df) == ROWS_ALL, rows(df)
        assert rows(df[df["id"] > 1]) == ROWS_ALL[1:], rows(df[df["id"] > 1])
        assert fake.refusals == [], fake.refusals
        no_secret_on_the_wire(fake)


def test_scan_parquet_of_an_s3_source_runs_a_filter_and_a_projection():
    with s3_fake() as fake, komira.Session() as s:
        lf = kpl.scan_parquet(s3(fake, f"s3://{BUCKET}/orders/*.parquet"), session=s)
        assert list(lf.schema) == ["id", "city"], lf.schema
        got = lf.filter(kpl.col("id") > 1).select("city").collect().to_arrow().to_pylist()
        assert sorted(r["city"] for r in got) == ["Lima", "Pune"], got
        assert fake.refusals == [], fake.refusals
        no_secret_on_the_wire(fake)


def test_read_parquet_over_azure_with_a_key_and_with_a_sas():
    with FakeAzure("acct", key=AZURE_KEY) as fake, komira.Session() as s:
        fake.put("box", "orders/part-0.parquet", PART_0)
        source = files(
            "az://box/orders/part-0.parquet",
            credential=AzureKey("az-key", account="acct", key=AZURE_KEY),
            endpoint=fake.endpoint,
        )
        assert rows(komira.read_parquet(source, session=s)) == ROWS_0
        assert fake.refusals == [], fake.refusals
        no_secret_on_the_wire(fake)
    with FakeAzure("acct", sas=SAS) as fake, komira.Session() as s:
        fake.put("box", "orders/part-0.parquet", PART_0)
        fake.put("box", "orders/part-1.parquet", PART_1)
        source = files(
            "az://box/orders/*.parquet",
            credential=AzureSas("az-sas", account="acct", sas=SAS),
            endpoint=fake.endpoint,
        )
        assert rows(kpl.scan_parquet(source, session=s)) == ROWS_ALL
        assert fake.refusals == [], fake.refusals


def test_a_local_files_source_reads_through_bind_and_equals_the_path_read():
    with scratch() as d, komira.Session() as s:
        path = os.path.join(d, "a.parquet")
        pq.write_table(pa.table({"id": pa.array([1, 2], pa.int64()), "city": ["Oslo", "Lima"]}), path)
        df = komira.read_parquet(files(path), session=s)
        assert rows(df) == rows(komira.read_parquet(path, session=s)) == ROWS_0
        assert list(df._sources) == ["#frame-source-1"], list(df._sources)
        lf = kpl.scan_parquet(files(os.path.join(d, "*.parquet")), session=s)
        assert rows(lf) == ROWS_0
        assert list(lf._sources) == ["#frame-source-2"], list(lf._sources)


# ---- what the plan holds --------------------------------------------------------


def test_the_plan_and_its_explain_hold_the_bound_name_and_no_secret_or_address():
    with s3_fake() as fake, komira.Session() as s:
        df = komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-0.parquet"), session=s)
        lf = kpl.scan_parquet(s3(fake, f"s3://{BUCKET}/orders/part-1.parquet"), session=s)
        for frame, name in ((df, b"#frame-source-1"), (lf, b"#frame-source-2")):
            plan = plan_of(frame)
            assert name in plan, plan
            holds_nothing_of(plan, fake)
            text = frame.explain()
            assert "orders/part-" in text, text
            holds_nothing_of(text, fake, bucket=False)


# ---- names, seals and concat ----------------------------------------------------


def test_two_reads_of_one_location_concat_into_one_frame():
    with s3_fake() as fake, komira.Session() as s:
        a = komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-0.parquet"), session=s)
        b = komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-0.parquet"), session=s)
        assert set(a._sources) == {"#frame-source-1"} and set(b._sources) == {"#frame-source-2"}
        both = komira.concat([a, b])
        assert set(both._sources) == {"#frame-source-1", "#frame-source-2"}, set(both._sources)
        assert rows(both) == sorted(ROWS_0 + ROWS_0, key=lambda r: r["id"])
        x = kpl.scan_parquet(s3(fake, f"s3://{BUCKET}/orders/part-1.parquet"), session=s)
        y = kpl.scan_parquet(s3(fake, f"s3://{BUCKET}/orders/part-1.parquet"), session=s)
        assert rows(kpl.concat([x, y])) == [{"id": 3, "city": "Pune"}] * 2
    with komira.Session() as other, s3_fake() as fake2:
        # The counter belongs to the session.
        c = komira.read_parquet(s3(fake2, f"s3://{BUCKET}/orders/part-0.parquet"), session=other)
        assert set(c._sources) == {"#frame-source-1"}, set(c._sources)


def test_sealing_a_credential_name_again_makes_earlier_frames_read_with_the_new_value():
    with s3_fake() as fake, komira.Session() as s:
        first = komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-0.parquet"), session=s)
        assert rows(first) == ROWS_0
        # The last seal of the name wins: a read with another value for it
        # (refused at bind, since the store refuses that value) leaves the name
        # holding that value, and the earlier frame runs with it.
        bad = raised(lambda: komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-1.parquet", secret=OTHER), session=s))
        assert isinstance(bad, KomiraError), repr(bad)
        e = raised(lambda: rows(first))
        assert isinstance(e, KomiraError), repr(e)
        for secret in SECRETS:
            assert secret not in str(e), str(e)
        # Sealing the right value again makes the earlier frame read again.
        komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-1.parquet"), session=s)
        assert rows(first) == ROWS_0
        no_secret_on_the_wire(fake)


def test_a_wrong_secret_is_refused_at_bind_naming_no_secret():
    with s3_fake() as fake, komira.Session() as s:
        e = raised(lambda: komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-0.parquet", secret=OTHER), session=s))
        assert isinstance(e, KomiraError), repr(e)
        assert e.status == -3 and e.step == "bind", (e.status, e.step, str(e))
        for secret in SECRETS:
            assert secret not in str(e), str(e)
        assert fake.refusals and {code for code, _ in fake.refusals} == {"SignatureDoesNotMatch"}, fake.refusals
        assert rows(komira.read_parquet(s3(fake, f"s3://{BUCKET}/orders/part-0.parquet"), session=s)) == ROWS_0
        no_secret_on_the_wire(fake)


# ---- CSV and JSON ---------------------------------------------------------------


def test_csv_and_json_readers_read_a_local_files_source_as_the_path():
    with scratch() as d, komira.Session() as s:
        csv = os.path.join(d, "a.csv")
        with open(csv, "w") as f:
            f.write("id,city\n1,Oslo\n2,Lima\n")
        jsonl = os.path.join(d, "a.jsonl")
        with open(jsonl, "w") as f:
            f.write('{"id": 1, "city": "Oslo"}\n{"id": 2, "city": "Lima"}\n')
        assert rows(komira.read_csv(files(csv), session=s)) == rows(komira.read_csv(csv, session=s)) == ROWS_0
        assert rows(komira.read_json(files(jsonl), lines=True, session=s)) == ROWS_0
        assert rows(kpl.scan_csv(files(csv), session=s)) == rows(kpl.scan_csv(csv, session=s)) == ROWS_0
        assert rows(kpl.scan_ndjson(files(jsonl), session=s)) == ROWS_0
        # No name was bound for them.
        assert s._frame_sources == 0


def test_csv_and_json_readers_refuse_an_object_store_source_before_any_request():
    with s3_fake() as fake, komira.Session() as s:
        source = s3(fake, f"s3://{BUCKET}/orders/a.csv")
        for reader, kind, call in TEXT_READERS:
            e = expect(lambda: call(source, s), UnsupportedOperation, BAD_SOURCE.format(reader, kind))
            assert e.code == "BIND_SOURCE_UNSUPPORTED", e.code
        assert fake.requests == [], fake.requests
        assert s._frame_sources == 0


def test_csv_and_json_readers_refuse_an_https_source_as_a_url_no_store_reads():
    missing = "an https:// source, with its credential rules, is not built (komira-ai/komira#2345)"
    with komira.Session() as s:
        source = files("https://example.invalid/orders.csv", credential=komira.ANONYMOUS)
        for reader, kind, call in TEXT_READERS:
            e = expect(lambda: call(source, s), UnsupportedOperation, URL_SOURCE.format(reader, kind, "https", missing))
            assert e.code == "STORAGE_URL_REFUSED", e.code
        assert s._frame_sources == 0


def test_csv_and_json_readers_refuse_a_scheme_no_store_reads():
    missing = "no store of this library reads 'ftp://' locations"
    with komira.Session() as s:
        source = files("ftp://example.invalid/orders.csv", credential=komira.ANONYMOUS)
        for reader, kind, call in TEXT_READERS:
            e = expect(lambda: call(source, s), UnsupportedOperation, URL_SOURCE.format(reader, kind, "ftp", missing))
            assert e.code == "STORAGE_URL_REFUSED", e.code
        assert s._frame_sources == 0


# ---- refusals -------------------------------------------------------------------


def test_an_https_source_is_refused_at_bind_as_unsupported():
    with komira.Session() as s:
        e = raised(lambda: komira.read_parquet(files("https://example.invalid/a.parquet"), session=s))
        assert type(e) is UnsupportedOperation, repr(e)
        assert e.code == "STORAGE_URL_REFUSED" and e.step == "bind", (e.code, e.step, str(e))


def test_a_string_url_is_still_refused_by_the_readers():
    with komira.Session() as s:
        for call in (
            lambda: komira.read_parquet("s3://bucket/a.parquet", session=s),
            lambda: kpl.scan_parquet("s3://bucket/a.parquet", session=s),
        ):
            e = raised(call)
            assert type(e) is UnsupportedOperation, repr(e)
            assert e.code == "STORAGE_URL_REFUSED", (e.code, str(e))


def test_scan_parquet_of_a_source_takes_no_hive_partitioning_but_none():
    with scratch() as d, komira.Session() as s:
        path = os.path.join(d, "a.parquet")
        pq.write_table(pa.table({"id": pa.array([1], pa.int64())}), path)
        for value in (True, False):
            e = raised(lambda: kpl.scan_parquet(files(path), hive_partitioning=value, session=s))
            assert type(e) is UnsupportedOperation, repr(e)
            assert str(e) == (
                f"scan_parquet(hive_partitioning={value!r}) with a komira.files source: the library reads the "
                "Hive columns of a source's files as it binds them; leave hive_partitioning=None"
            ), str(e)
        assert s._frame_sources == 0


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 1015, komira.abi_version()
    tests = [
        value
        for name, value in list(globals().items())
        if name.startswith("test_") and callable(value) and value.__module__ == __name__
    ]
    for test in tests:
        test()
        print("ok", test.__name__)
    print("frame_files_source: {} cases on libkomira {}".format(len(tests), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
