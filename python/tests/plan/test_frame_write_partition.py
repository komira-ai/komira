"""Partition columns on the Parquet write terminals, with no libkomira: the
pandas-shaped `to_parquet(path, partition_cols=...)` and the polars-shaped
`sink_parquet(PartitionBy(path, key=..., include_key=False))`, over a frame of a stand-in session
whose file schema is written here and whose plan door records the envelope
it is given. Checked:

- test_partition_cols_put_the_columns_on_the_write_target: the envelope
  carries the names in the order given, declares format version 7, and its
  plan, path and codec are those of the same write without them;
- test_sink_parquet_partition_by_puts_the_columns_on_the_write_target: the
  same for the polars shape, a `PartitionBy` as the path, with polars'
  default codec, zstd;
- test_one_name_is_a_list_of_one: a str names one column, as a list of it
  does; a tuple is taken as a list;
- test_without_partition_columns_the_envelope_is_unchanged: None, the
  default, sends the bytes of the call without the argument, version 5 and
  no partition columns; a polars path that is not a `PartitionBy` is one
  file;
- test_partition_argument_refusals_run_nothing: a column the frame lacks
  (KeyError naming it and the frame's columns), an empty list, a name given
  twice, every column named, a value that is not a str or a list of str,
  each by exact class and message, for both shapes, and the session runs
  nothing;
- test_partition_by_keeps_polars_errors_and_refuses_what_komira_does_not_write:
  `PartitionBy` raises polars' own ValueErrors (no key and no limit,
  `include_key` without a key), refuses by name an `include_key` other than
  False, a `file_path_provider`, `max_rows_per_file` and
  `approximate_bytes_per_file`, and `sink_csv` and `sink_ndjson` refuse a
  `PartitionBy` path, each before anything runs;
- test_the_write_target_node_checks_its_partition_columns: `WriteTarget` and
  `Write` of komira._ops refuse the same lists when built directly, and a
  JSON target with partition columns;
- test_a_partitioned_write_over_a_scan_with_an_access_is_format_7: the
  encoder declares the highest floor the envelope needs.

    test_frame_write_partition.py
"""

import os
import pathlib
import tempfile

import komira.pl as kpl
from komira import Session, UnsupportedOperation, _ops
from komira._frame import DataFrame
from komira._ops import Field, Scan, Write, WriteTarget
from komira._plan import binding_source, encode_plan, parquet_source
from komira._plan._wire import arrow_id, field, pb, vocab
from komira.plan.v1 import bound_source_pb2 as bound

# Never opened: the stand-in answers its schema.
PATH = os.path.join(tempfile.gettempdir(), "partition_source.parquet")
OUT = os.path.join(tempfile.gettempdir(), "partition_out")
TYPES = (("id", "int64"), ("amount", "int64"), ("year", "int64"), ("month", "int64"))
COLUMNS = "id, amount, year, month"


class StandIn(Session):
    """A session with no library: the schema of PATH, and every write
    recorded and answered with its row count."""

    def __init__(self):
        self.ran = []

    def _schema_bytes(self):
        return pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in TYPES]).SerializeToString()

    def _parquet_schema(self, path):
        return self._schema_bytes()

    def _plan_write(self, plan):
        self.ran.append(plan)
        return 4

    def close(self):
        pass


def pandas_frame(s):
    sources = {PATH: parquet_source(PATH, s._schema_bytes())}
    return DataFrame._new(s, _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in TYPES)), sources)


def polars_frame(s):
    return kpl.scan_parquet(PATH, session=s)


def by(key, path=OUT):
    return kpl.PartitionBy(path, key=key, include_key=False)


def envelope(s):
    return pb.WirePlanEnvelope.FromString(s.ran[-1])


def raised(call):
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refused(call, cls, message):
    e = raised(call)
    assert type(e) is cls, (type(e), e)
    # A KeyError's str() is its message quoted; args[0] is the message.
    text = e.args[0] if isinstance(e, KeyError) else str(e)
    assert text == message, text


def test_partition_cols_put_the_columns_on_the_write_target():
    s = StandIn()
    df = pandas_frame(s)
    assert df.to_parquet(OUT, compression="zstd") is None
    plain = envelope(s)
    assert df.to_parquet(OUT, compression="zstd", partition_cols=["year", "month"]) is None
    sent = envelope(s)
    assert sent.format_version == 7, sent.format_version
    assert list(sent.write_target.partition_by) == ["year", "month"]
    assert sent.write_target.path == OUT
    assert (sent.write_target.format, sent.write_target.codec) == (vocab.WFMT_PARQUET, vocab.WCOMP_ZSTD)
    assert sent.plan == plain.plan
    # The order given is the order of the directory levels.
    df.to_parquet(OUT, partition_cols=["month", "year"])
    assert list(envelope(s).write_target.partition_by) == ["month", "year"]
    assert envelope(s).write_target.codec == vocab.WCOMP_SNAPPY


def test_sink_parquet_partition_by_puts_the_columns_on_the_write_target():
    s = StandIn()
    lf = polars_frame(s).filter(kpl.col("amount") > 10).sort("id")
    lf.sink_parquet(OUT)
    plain = envelope(s)
    assert lf.sink_parquet(by(["year", "month"])) is None
    sent = envelope(s)
    assert sent.format_version == 7, sent.format_version
    assert list(sent.write_target.partition_by) == ["year", "month"]
    assert (sent.write_target.path, sent.write_target.format, sent.write_target.codec) == (
        OUT,
        vocab.WFMT_PARQUET,
        vocab.WCOMP_ZSTD,
    )
    assert sent.plan == plain.plan


def test_one_name_is_a_list_of_one():
    s = StandIn()
    pandas_frame(s).to_parquet(OUT, partition_cols=["year"])
    listed = s.ran[-1]
    pandas_frame(s).to_parquet(OUT, partition_cols="year")
    assert s.ran[-1] == listed
    pandas_frame(s).to_parquet(OUT, partition_cols=("year",))
    assert s.ran[-1] == listed
    assert list(envelope(s).write_target.partition_by) == ["year"]
    polars_frame(s).sink_parquet(by(["year", "month"]))
    listed = s.ran[-1]
    polars_frame(s).sink_parquet(by(("year", "month")))
    assert s.ran[-1] == listed
    polars_frame(s).sink_parquet(by("month"))
    assert list(envelope(s).write_target.partition_by) == ["month"]


def test_without_partition_columns_the_envelope_is_unchanged():
    s = StandIn()
    pandas_frame(s).to_parquet(OUT)
    plain = s.ran[-1]
    pandas_frame(s).to_parquet(OUT, partition_cols=None)
    assert s.ran[-1] == plain
    assert envelope(s).format_version == 5
    assert list(envelope(s).write_target.partition_by) == []
    polars_frame(s).sink_parquet(OUT)
    plain = s.ran[-1]
    polars_frame(s).sink_parquet(pathlib.Path(OUT))
    assert s.ran[-1] == plain
    assert envelope(s).format_version == 5
    assert list(envelope(s).write_target.partition_by) == []


def test_partition_argument_refusals_run_nothing():
    s = StandIn()
    df, lf = pandas_frame(s), polars_frame(s)
    every = "komira writes at least one column into each file: leave a column out of the partition"
    for verb, name, call in (
        ("to_parquet", "partition_cols", lambda v: df.to_parquet(OUT, partition_cols=v)),
        ("PartitionBy", "key", lambda v: lf.sink_parquet(by(v))),
    ):
        cases = [
            (["year", "day"], KeyError, f"no column named 'day' in this frame; the frame's columns are: {COLUMNS}"),
            ("Year", KeyError, f"no column named 'Year' in this frame; the closest is 'year'; the frame's columns are: {COLUMNS}"),
            ("", KeyError, f"no column named '' in this frame; the frame's columns are: {COLUMNS}"),
            ([], ValueError, f"{verb}({name}=[]) names no column: pass None to write one file"),
            ((), ValueError, f"{verb}({name}=()) names no column: pass None to write one file"),
            (["year", "month", "year"], ValueError,
             f"{verb}({name}=['year', 'month', 'year']) names the column 'year' twice"),
            (["month", "year", "amount", "id"], UnsupportedOperation,
             f"{verb}({name}=['month', 'year', 'amount', 'id']) is not supported: {every}"),
            (3, TypeError, f"{verb} {name} must be a str or a list of str, not int"),
            ({"year"}, TypeError, f"{verb} {name} must be a str or a list of str, not set"),
            (["year", 2], TypeError, f"{verb} {name} must hold str, not int"),
        ]
        for value, cls, message in cases:
            refused(lambda: call(value), cls, message)
    assert s.ran == []


def test_partition_by_keeps_polars_errors_and_refuses_what_komira_does_not_write():
    s = StandIn()
    lf = polars_frame(s)
    keys_out = (
        "komira keeps the partition columns out of the files, as SQL COPY ... PARTITION_BY writes them: "
        "pass include_key=False"
    )
    refused(
        lambda: kpl.PartitionBy(OUT),
        ValueError,
        "at least one of ('key', 'max_rows_per_file', 'approximate_bytes_per_file') must be specified for PartitionBy",
    )
    refused(
        lambda: kpl.PartitionBy(OUT, max_rows_per_file=10, include_key=False),
        ValueError,
        "cannot use 'include_key' without specifying 'key'",
    )
    for kwargs, message in (
        ({"key": "year"}, f"PartitionBy(include_key=None) is not supported: {keys_out}"),
        ({"key": "year", "include_key": True}, f"PartitionBy(include_key=True) is not supported: {keys_out}"),
        (
            {"key": "year", "include_key": False, "file_path_provider": str},
            "PartitionBy(file_path_provider=<class 'str'>) is not supported: komira names each file data_0.parquet",
        ),
        (
            {"key": "year", "include_key": False, "max_rows_per_file": 10},
            "PartitionBy(max_rows_per_file=10) is not supported: komira writes one file per partition",
        ),
        (
            {"key": "year", "include_key": False, "approximate_bytes_per_file": None},
            "PartitionBy(approximate_bytes_per_file=None) is not supported: komira writes one file per partition",
        ),
        (
            {"max_rows_per_file": 10},
            "PartitionBy(max_rows_per_file=10) is not supported: komira writes one file per partition",
        ),
        (
            {"approximate_bytes_per_file": 1000},
            "PartitionBy(approximate_bytes_per_file=1000) is not supported: komira writes one file per partition",
        ),
    ):
        refused(lambda: kpl.PartitionBy(OUT, **kwargs), UnsupportedOperation, message)
    for verb, call in (("sink_csv", lf.sink_csv), ("sink_ndjson", lf.sink_ndjson)):
        refused(
            lambda: call(by("year")),
            UnsupportedOperation,
            f"{verb}() of a PartitionBy is not supported: komira writes a partitioned dataset with sink_parquet",
        )
    assert s.ran == []


def test_the_write_target_node_checks_its_partition_columns():
    s = StandIn()
    scan = pandas_frame(s)._plan
    target = WriteTarget("/out/d", "parquet", None, ("year", "month"))
    assert target.partition_by == ("year", "month")
    assert WriteTarget("/out/d", "parquet").partition_by == ()
    assert target != WriteTarget("/out/d", "parquet")
    assert Write(scan, target).target is target
    assert WriteTarget("/out/d", "csv", "gzip", ("year",)).partition_by == ("year",)
    refused(
        lambda: WriteTarget("/out/d", "parquet", None, ["year"]),
        TypeError,
        "WriteTarget.partition_by must be a tuple, not list",
    )
    refused(lambda: WriteTarget("/out/d", "parquet", None, ("",)), ValueError, "WriteTarget.partition_by must not be empty")
    refused(
        lambda: WriteTarget("/out/d", "parquet", None, ("year", "year")),
        ValueError,
        "WriteTarget.partition_by names the column 'year' twice",
    )
    refused(
        lambda: WriteTarget("/out/d", "jsonl", None, ("year",)),
        ValueError,
        "WriteTarget: partition columns are written for parquet or csv, not jsonl",
    )
    refused(
        lambda: Write(scan, WriteTarget("/out/d", "parquet", None, ("day",))),
        KeyError,
        f"no column named 'day' in this frame; the frame's columns are: {COLUMNS}",
    )
    refused(
        lambda: Write(scan, WriteTarget("/out/d", "parquet", None, ("id", "amount", "year", "month"))),
        ValueError,
        "Write: the partition columns name every column of the plan's output (id, amount, year, month)",
    )


def test_a_partitioned_write_over_a_scan_with_an_access_is_format_7():
    binding = pb.WireScanBinding(
        kind_name="komira.x",
        schema=pb.WireSchema(fields=[field("k", arrow_id("int64"), True), field("v", arrow_id("int64"), True)]),
        orientation=vocab.SOURCE_KIND_ROW,
        variant_tag=vocab.SOURCE_VARIANT_CSV,
        access=bound.WireSourceAccess(credential="uri.0123456789abcdef"),
    )
    node = Scan("/data/x", "csv", (Field("k", "int64"), Field("v", "int64")))
    sources = {"/data/x": binding_source(binding.SerializeToString())}
    assert encode_plan(Write(node, WriteTarget("/out/d", "parquet")), sources).format_version == 6
    out = encode_plan(Write(node, WriteTarget("/out/d", "parquet", None, ("k",))), sources)
    assert out.format_version == 7
    assert out.plan.scan.source.binding.access.credential == "uri.0123456789abcdef"
    assert list(out.write_target.partition_by) == ["k"]


def main():
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("frame_write_partition: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    main()
