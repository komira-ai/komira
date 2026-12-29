"""`LazyFrame.join_where` of komira.pl (komira/pl/_frame.py, komira/pl/_join.py)
as plans, with no library.

Frames are scans of a stand-in session, a `Session` whose file schemas are
written here as the engine's `WireSchema` bytes and whose terminals record the
plan bytes they are given. Checked:

- the plan: `join_where(other, *predicates)` is the cross join of the two
  frames, the right columns named as polars names them, filtered by every
  predicate: the plan of `join(other, how="cross").filter(*predicates)`, for
  `is_between` of two right columns, for two predicates, for an equality and
  a range joined by `&`;
- the columns: the left frame's, then the right one's, a name the left has
  suffixed with `_right` or the caller's `suffix`, which a predicate names it
  by; the frame is unordered and holds the sources of both frames;
- every refusal, by type and full message: no predicate, a predicate that is
  not an expression, an aggregate in a predicate, another frame that is not a
  LazyFrame or is of another session, an empty suffix, a suffixed name the
  left frame already has, and a predicate that names a column neither frame
  gives;
- `join_where` is in no refusal table of komira.pl;
- `collect()` hands the session the bytes of a `WirePlanEnvelope` that holds
  no SQL text.

The test loads no library and is of the `pl/` family (python/tests/BUCK): it
runs on each supported minor, with the generated plan modules, protobuf 7.36.2
and pyarrow.

    test_pl_join_where.py
"""

import os
import tempfile

import komira.pl as kpl
from komira import Session, UnsupportedOperation
from komira.pl import _names, col
from komira._plan._wire import arrow_id, field, pb

# Never opened: the stand-in answers its schema.
PATH = os.path.join(tempfile.gettempdir(), "join_where_readings.parquet")
PATH_B = os.path.join(tempfile.gettempdir(), "join_where_bands.parquet")
PATH_X = os.path.join(tempfile.gettempdir(), "join_where_suffixed.parquet")
TYPES = [("id", "int64"), ("reading", "int64"), ("level", "float64")]
BTYPES = [("id", "int64"), ("band", "string"), ("lo", "int64"), ("hi", "int64")]
# A left file that already has the `id_right` a joined `id` would be named.
XTYPES = [("id", "int64"), ("reading", "int64"), ("id_right", "int64")]


class StandIn(Session):
    """A session with no library: schemas from `schemas`, plans recorded."""

    def __init__(self, schemas):
        self.schemas = schemas
        self.ran = []

    def _parquet_schema(self, path):
        fields = [field(n, arrow_id(t), True) for n, t in self.schemas[path]]
        return pb.WireSchema(fields=fields).SerializeToString()

    def _plan_stream(self, plan, progress=None):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


SESSION = StandIn({PATH: TYPES, PATH_B: BTYPES, PATH_X: XTYPES})


def readings():
    return kpl.scan_parquet(PATH, session=SESSION)


def bands():
    return kpl.scan_parquet(PATH_B, session=SESSION)


def raised(call):
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refused(call, cls, message):
    e = raised(call)
    assert type(e) is cls, (type(e), e)
    assert str(e) == message, str(e)


IN_BAND = col("reading").is_between(col("lo"), col("hi"))


# --- the plan -----------------------------------------------------------------


def test_join_where_is_the_cross_join_filtered_by_the_predicate():
    lf = readings().join_where(bands(), IN_BAND)
    assert lf._plan == readings().join(bands(), how="cross").filter(IN_BAND)._plan
    assert lf.columns == ["id", "reading", "level", "id_right", "band", "lo", "hi"]
    assert lf._order is None


def test_join_where_with_two_predicates_keeps_the_rows_where_both_are_true():
    preds = (col("reading") >= col("lo"), col("reading") < col("hi"))
    lf = readings().join_where(bands(), *preds)
    assert lf._plan == readings().join(bands(), how="cross").filter(*preds)._plan


def test_join_where_takes_an_equality_and_a_range_together():
    pred = (col("id") == col("id_right")) & (col("reading") >= col("lo"))
    lf = readings().join_where(bands(), pred)
    assert lf._plan == readings().join(bands(), how="cross").filter(pred)._plan


def test_join_where_names_a_colliding_right_column_with_the_suffix_a_predicate_names():
    lf = readings().join_where(bands(), col("id") != col("id_b"), suffix="_b")
    assert lf._plan == readings().join(bands(), how="cross", suffix="_b").filter(col("id") != col("id_b"))._plan
    assert lf.columns == ["id", "reading", "level", "id_b", "band", "lo", "hi"]


def test_join_where_holds_the_sources_of_both_frames():
    lf = readings().join_where(bands(), IN_BAND)
    assert sorted(lf._sources) == sorted([PATH, PATH_B])


# --- refusals -----------------------------------------------------------------


def test_join_where_refuses_what_polars_refuses_or_a_plan_cannot_hold():
    refused(lambda: readings().join_where(bands()), ValueError, "join_where needs at least one predicate")
    refused(
        lambda: readings().join_where(bands(), True),
        TypeError,
        "join_where takes komira.pl expressions, not bool",
    )
    refused(
        lambda: readings().join_where(bands(), col("reading") > col("lo").mean()),
        UnsupportedOperation,
        "join_where: a predicate compares a row of each frame, and an aggregate in one is not supported; "
        "aggregate first, then join",
    )
    refused(lambda: readings().join_where(1, IN_BAND), TypeError, "join_where takes a komira.pl LazyFrame, not int")
    other = StandIn({PATH_B: BTYPES})
    refused(
        lambda: readings().join_where(kpl.scan_parquet(PATH_B, session=other), IN_BAND),
        UnsupportedOperation,
        "join_where: the other frame runs on another session than this one; frames of two sessions never meet",
    )
    refused(
        lambda: readings().join_where(bands(), IN_BAND, suffix=""),
        TypeError,
        "join_where: suffix must be a non-empty str",
    )
    refused(
        lambda: kpl.scan_parquet(PATH_X, session=SESSION).join_where(bands(), IN_BAND),
        ValueError,
        "join_where: the right column 'id' would be named 'id_right', which the output already has; "
        "rename one side's column first",
    )


def test_join_where_refuses_a_predicate_that_names_a_column_neither_frame_gives():
    e = raised(lambda: readings().join_where(bands(), col("reading") > col("nope")))
    assert "nope" in str(e), str(e)


def test_join_where_is_in_no_refusal_table():
    assert "join_where" not in _names.TABLES["LazyFrame"]
    assert "join_where" not in _names.MODULE


# --- the terminal ---------------------------------------------------------------


def test_collect_hands_the_session_plan_bytes_with_no_sql_text():
    SESSION.ran.clear()
    lf = readings().join_where(bands(), IN_BAND)
    assert lf.collect() == "result"
    assert len(SESSION.ran) == 1
    plan = SESSION.ran[0]
    envelope = pb.WirePlanEnvelope()
    envelope.ParseFromString(plan)
    for word in (b"SELECT", b"FROM", b"JOIN", b"WHERE", b"BETWEEN"):
        assert word not in plan, word
    assert [f.name for f in envelope.plan.output_schema.fields] == lf.columns


def main():
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl_join_where: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    main()
