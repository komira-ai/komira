"""`Series.map(f)` and the public `komira.udf` (komira/_series_map.py) over a
frame `komira.read_parquet` made, on the real libkomira and CPython 3.13
(`series_map_test`). Nothing here runs a UDF: the engine runs the plans in
the installed wheel's test (test_udf_installed.py). Checked:

- `komira.udf` is the capture's decorator, and a decorated function is still
  the function;
- `df["x"].map(f)` of a `scalar` `komira.udf` is a Series of the function's
  return type; `assign` and `df["y"] = ...` make it a column, the other
  columns kept, and the plan carries one `UdfRef` with the function's entry,
  its kind and its null mode; a sorted frame stays sorted;
- a `map_batches_column` function is a `MAP_BATCHES_COLUMN` call, and the
  map of an expression is a call on that expression;
- a plain function is a `scalar` call whose null mode is pandas'
  `na_action`: `MANUAL` for None, `PROPAGATE` for "ignore";
- refused by exact message: a dict, a Series and an int as the function;
  `na_action` with a `komira.udf` and an `na_action` pandas does not have;
  a `row` and a `map_batches_frame` function; a function of two arguments
  and a keyword-only one (a second parameter with a default is taken); a
  lambda and a plain function with no return type (the capture's codes); a
  `komira.udf` given to `assign` or `df[...]` as a function of the frame;
  `map` of a semi-join condition and of a Series a later `df["x"] = ...`
  made stale.

    test_series_map.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import os
import sys
import tempfile

import komira
from komira import _native

from fixtures.udfs import mapped

FAILED = []


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and str(e) == message, repr(e)


def envelope(frame):
    from komira.plan.v1 import plan_pb2

    out = plan_pb2.WirePlanEnvelope()
    out.ParseFromString(frame._plan_bytes())
    return out


def the_ref(frame):
    refs = envelope(frame).udfs
    assert len(refs) == 1, refs
    return refs[0]


def test_komira_udf_is_the_capture_decorator_and_keeps_the_function(df):
    import komira._capture as capture

    assert komira.udf is capture.udf
    assert "udf" in komira.__all__
    assert mapped.double(21) == 42
    assert mapped.double.__name__ == "double"


def test_map_of_a_scalar_udf_is_a_column_of_its_return_type(df):
    from komira.plan.v1 import plan_pb2 as pb

    s = df["a"].map(mapped.double)
    assert s.dtype == "int64", s.dtype
    out = df.assign(y=s)
    assert out.columns == ["a", "b", "s", "y"], out.columns
    assert out.dtypes["y"] == "int64", out.dtypes
    ref = the_ref(out)
    assert ref.code.entry == "fixtures.udfs.mapped:double", ref.code.entry
    assert ref.kind == pb.SCALAR and ref.null_mode == pb.UDF_NULL_PROPAGATE, ref
    manual = the_ref(df.assign(y=df["a"].map(mapped.double_manual)))
    assert manual.null_mode == pb.UDF_NULL_MANUAL, manual


def test_setting_a_column_to_a_map_replaces_it_in_place(df):
    copy = df.copy()
    copy["a"] = copy["a"].map(mapped.double)
    assert copy.columns == ["a", "b", "s"], copy.columns
    assert the_ref(copy).code.entry == "fixtures.udfs.mapped:double"


def test_a_sorted_frame_stays_sorted_under_a_map_column(df):
    out = df.sort_values("b").assign(y=lambda d: d["a"].map(mapped.double))
    assert out._order() is not None and [k.column for k in out._order()] == ["b"], out._plan


def test_map_of_a_batch_function_and_of_an_expression(df):
    from komira.plan.v1 import plan_pb2 as pb

    out = df.assign(y=df["a"].map(mapped.shifted))
    assert the_ref(out).kind == pb.MAP_BATCHES_COLUMN
    out = df.assign(y=(df["a"] + 1).map(mapped.double))
    assert the_ref(out).kind == pb.SCALAR and out.dtypes["y"] == "int64"


def test_a_plain_function_takes_its_null_mode_from_na_action(df):
    from komira.plan.v1 import plan_pb2 as pb

    calls = df.assign(y=df["a"].map(mapped.plain))
    ref = the_ref(calls)
    assert ref.code.entry == "fixtures.udfs.mapped:plain" and ref.kind == pb.SCALAR, ref
    assert ref.null_mode == pb.UDF_NULL_MANUAL and calls.dtypes["y"] == "large_string", (ref, calls.dtypes)
    ignored = the_ref(df.assign(y=df["a"].map(mapped.plain, na_action="ignore")))
    assert ignored.null_mode == pb.UDF_NULL_PROPAGATE, ignored
    defaulted = df.assign(y=df["a"].map(mapped.plain_with_default))
    assert the_ref(defaulted).code.entry == "fixtures.udfs.mapped:plain_with_default"


def test_what_is_not_a_function_is_refused(df):
    for arg, kind in (({1: 2}, "dict"), (df["b"], "Series"), (3, "int")):
        refuses(
            lambda: df["a"].map(arg),
            komira.UnsupportedOperation,
            f"Series.map(arg) takes a function, not a {kind}: a lookup of the values in a dict or a Series is not "
            "supported; replace(to_replace, value) puts values where listed ones are",
        )


def test_na_action_is_pandas_and_only_for_a_plain_function(df):
    refuses(
        lambda: df["a"].map(mapped.plain, na_action="skip"),
        ValueError,
        "na_action must either be 'ignore' or None, 'skip' was passed",
    )
    refuses(
        lambda: df["a"].map(mapped.plain, na_action=["ignore"]),
        ValueError,
        "na_action must either be 'ignore' or None, ['ignore'] was passed",
    )
    refuses(
        lambda: df["a"].map(mapped.double, na_action="ignore"),
        komira.UnsupportedOperation,
        "Series.map(f, na_action='ignore') is for a plain function: `double()` is a komira.udf, whose null_mode= "
        "says what a null gives (null_mode='propagate': a null, without a call)",
    )


def test_a_row_or_frame_function_is_refused(df):
    for fn, kind in ((mapped.row_a, "row"), (mapped.frame_a, "map_batches_frame")):
        refuses(
            lambda: df["a"].map(fn),
            komira.UnsupportedOperation,
            f"Series.map(f) calls f on the values of one Series, and `{fn.__name__}()` is a {kind} function, "
            "which reads columns of the frame: no verb runs a row or map_batches_frame function yet",
        )


def test_a_function_that_cannot_take_one_value_is_refused(df):
    refuses(
        lambda: df["a"].map(mapped.pair),
        TypeError,
        "Series.map(f) calls `pair(a: int, b: int) -> int` with one value, and it cannot be called with one argument",
    )
    refuses(
        lambda: df["a"].map(mapped.keyword_only),
        TypeError,
        "Series.map(f) calls `keyword_only(*, x: int) -> int` with one value, and it cannot be called with one "
        "argument",
    )


def test_what_the_capture_cannot_take_is_refused_with_its_code(df):
    from komira._ops._dtype import CARRIED

    identity = lambda x: x  # noqa: E731 (the refusal names the lambda)
    refuses(
        lambda: df["a"].map(identity),
        komira.UnsupportedOperation,
        f"UDF_CAPTURE_UNSUPPORTED: `{identity.__qualname__}` is a lambda. A UDF is a function defined at the top "
        "level of a .py module: move it to a module and import it",
    )
    refuses(
        lambda: df["a"].map(mapped.plain_no_return_hint),
        komira.UnsupportedOperation,
        "UDF_RETURN_TYPE_MISSING: `plain_no_return_hint()` has no return type. Annotate it "
        "(`def plain_no_return_hint(...) -> int`) or pass return_dtype= to udf (`@udf(return_dtype=\"int64\")`); "
        f"a lambda takes return_dtype=. The carried types are {CARRIED}",
    )


def test_a_udf_as_a_function_of_the_frame_is_refused(df):
    refuses(
        lambda: df.assign(y=mapped.double),
        komira.UnsupportedOperation,
        "assign(y=...) calls a function with the frame, and `double()` is a komira.udf, which the engine calls on "
        'the values of a column: give the column of it, as df["column"].map(f)',
    )
    refuses(
        lambda: df[mapped.double],
        komira.UnsupportedOperation,
        "df[f] calls a function with the frame, and `double()` is a komira.udf, which the engine calls on the "
        'values of a column: give the column of it, as df["column"].map(f)',
    )


def test_map_of_a_condition_or_a_stale_series_is_refused(df):
    other = df.copy()
    condition = df["a"].isin(other["a"])
    refuses(
        lambda: condition.map(mapped.double),
        komira.UnsupportedOperation,
        "isin() with another Series is a semi join, which is a condition of df[...] and nothing else: "
        'filter with it alone, as df[df["k"].isin(other["k"])], and filter that frame by the other conditions',
    )
    copy = df.copy()
    stale = copy["a"]
    copy["b"] = copy["a"]
    refuses(
        lambda: stale.map(mapped.double),
        komira.UnsupportedOperation,
        'this Series was taken from its frame before df["name"] = ... replaced the frame\'s columns: '
        "take it from the frame again",
    )


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    import pyarrow as pa
    import pyarrow.parquet as pq

    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    with tempfile.TemporaryDirectory() as work:
        path = os.path.join(work, "t.parquet")
        table = pa.table(
            {
                "a": pa.array([1, None, 3], pa.int64()),
                "b": pa.array([3, 2, 1], pa.int64()),
                "s": pa.array(["x", None, "z"], pa.string()),
            }
        )
        pq.write_table(table, path)
        df = komira.read_parquet(path)
        for name, test in tests:
            try:
                test(df)
            except AssertionError as e:
                FAILED.append(f"{name}: {e}")
    assert not FAILED, "{} of {} tests failed:\n".format(len(FAILED), len(tests)) + "\n".join(FAILED)
    print("series map: {} tests".format(len(tests)))


if __name__ == "__main__":
    main(sys.argv[1:])
