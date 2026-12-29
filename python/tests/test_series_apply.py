"""`Series.apply(func)` (komira/_series_map.py) over a frame
`komira.read_parquet` made, on the real libkomira and CPython 3.13
(`series_apply_test`). Nothing here runs a UDF: the engine runs the plans in
the installed wheel's test (test_series_apply_installed.py). Checked:

- `df["x"].apply(f)` is the column `df["x"].map(f)` is, byte for byte in the
  plan: for a `scalar` `komira.udf` (its own null mode kept), for a plain
  function (called with every value: `MANUAL`, as `map` with
  `na_action=None`), for a `map_batches_column` function and for an
  expression; `by_row="compat"` and an empty `args` are pandas' defaults and
  change nothing, and the column's dtype is the function's return type;
- refused by exact message: `by_row` other than "compat" and False (a
  `ValueError`, as pandas' `agg` words it), a method name, a list, a tuple and
  a dict of functions, a value that is no function, `by_row=False`, `args` and
  keyword arguments for the function; and what `map` refuses, worded with
  `Series.apply`: a `row` and a `map_batches_frame` function, a function of
  two arguments, a lambda and a return hint that names no carried type (the
  capture's codes); `apply` of a semi-join condition and of a stale Series.

    test_series_apply.py --lib-dir <dir> --runtime-dir <dir>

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


def test_apply_of_a_udf_is_the_column_map_makes(df):
    from komira.plan.v1 import plan_pb2 as pb

    applied = df.assign(y=df["a"].apply(mapped.double))
    assert applied.columns == ["a", "b", "s", "y"] and applied.dtypes["y"] == "int64", applied.dtypes
    assert applied._plan_bytes() == df.assign(y=df["a"].map(mapped.double))._plan_bytes()
    ref = the_ref(applied)
    assert ref.code.entry == "fixtures.udfs.mapped:double", ref.code.entry
    assert ref.kind == pb.SCALAR and ref.null_mode == pb.UDF_NULL_PROPAGATE, ref
    manual = the_ref(df.assign(y=df["a"].apply(mapped.double_manual)))
    assert manual.null_mode == pb.UDF_NULL_MANUAL, manual


def test_apply_of_a_plain_function_calls_it_with_every_value(df):
    from komira.plan.v1 import plan_pb2 as pb

    applied = df.assign(y=df["a"].apply(mapped.plain))
    ref = the_ref(applied)
    assert ref.code.entry == "fixtures.udfs.mapped:plain" and ref.kind == pb.SCALAR, ref
    assert ref.null_mode == pb.UDF_NULL_MANUAL and applied.dtypes["y"] == "large_string", (ref, applied.dtypes)
    assert applied._plan_bytes() == df.assign(y=df["a"].map(mapped.plain, na_action=None))._plan_bytes()
    defaulted = df.assign(y=df["a"].apply(mapped.plain_with_default))
    assert the_ref(defaulted).code.entry == "fixtures.udfs.mapped:plain_with_default"


def test_pandas_defaults_change_nothing(df):
    want = df.assign(y=df["a"].apply(mapped.plain))._plan_bytes()
    for got in (
        df.assign(y=df["a"].apply(mapped.plain, ()))._plan_bytes(),
        df.assign(y=df["a"].apply(mapped.plain, args=[], by_row="compat"))._plan_bytes(),
    ):
        assert got == want


def test_apply_of_a_batch_function_and_of_an_expression(df):
    from komira.plan.v1 import plan_pb2 as pb

    assert the_ref(df.assign(y=df["a"].apply(mapped.shifted))).kind == pb.MAP_BATCHES_COLUMN
    out = df.assign(y=(df["a"] + 1).apply(mapped.double))
    assert the_ref(out).kind == pb.SCALAR and out.dtypes["y"] == "int64"
    assert out._plan_bytes() == df.assign(y=(df["a"] + 1).map(mapped.double))._plan_bytes()


def test_a_wrong_by_row_is_a_value_error(df):
    for by_row, shown in (("rows", "rows"), (True, "True"), (None, "None")):
        refuses(lambda: df["a"].apply(mapped.plain, by_row=by_row), ValueError, f"by_row={shown} not allowed")


def test_what_pandas_does_not_call_on_each_value_is_refused(df):
    refuses(
        lambda: df["a"].apply("sum"),
        komira.UnsupportedOperation,
        "Series.apply('sum') names a method, which pandas calls on the Series: call the method itself, as "
        "s.sum(), or give a function",
    )
    for funcs, kind in (([mapped.plain], "list"), ((mapped.plain,), "tuple"), ({"y": mapped.plain}, "dict")):
        refuses(
            lambda: df["a"].apply(funcs),
            komira.UnsupportedOperation,
            f"Series.apply(func) takes one function, not a {kind} of them, which pandas aggregates with: apply "
            "each function to make a column of its own, as df.assign(a=s.apply(f), b=s.apply(g))",
        )
    for value, kind in ((3, "int"), (df["b"], "Series"), (None, "NoneType")):
        refuses(
            lambda: df["a"].apply(value),
            komira.UnsupportedOperation,
            f"Series.apply(func) takes a function, not a {kind}",
        )
    for fn, name in ((mapped.plain, "plain"), (mapped.double, "double")):
        refuses(
            lambda: df["a"].apply(fn, by_row=False),
            komira.UnsupportedOperation,
            f"Series.apply(func, by_row=False) calls `{name}()` with the whole Series, and the engine calls a "
            "Python function on each value: leave by_row='compat'",
        )


def test_arguments_for_the_function_are_refused(df):
    message = (
        "Series.apply(func, args=..., **kwargs) calls `plain_with_default()` with more than the value, and the "
        "engine calls it with the value alone: give a function of the value alone, defined at the top level of a "
        ".py module"
    )
    for call in (
        lambda: df["a"].apply(mapped.plain_with_default, args=(2,)),
        lambda: df["a"].apply(mapped.plain_with_default, (2,)),
        lambda: df["a"].apply(mapped.plain_with_default, step=2),
        lambda: df["a"].apply(mapped.plain_with_default, args=5),
    ):
        refuses(call, komira.UnsupportedOperation, message)


def test_what_map_refuses_is_refused_by_apply(df):
    from komira._capture._types import _HINT_MAP
    from komira._ops._dtype import CARRIED

    for fn, kind in ((mapped.row_a, "row"), (mapped.frame_a, "map_batches_frame")):
        refuses(
            lambda: df["a"].apply(fn),
            komira.UnsupportedOperation,
            f"Series.apply(f) calls f on the values of one Series, and `{fn.__name__}()` is a {kind} function, "
            "which reads columns of the frame: no verb runs a row or map_batches_frame function yet",
        )
    refuses(
        lambda: df["a"].apply(mapped.pair),
        TypeError,
        "Series.apply(f) calls `pair(a: int, b: int) -> int` with one value, and it cannot be called with one "
        "argument",
    )
    identity = lambda x: x  # noqa: E731 (the refusal names the lambda)
    refuses(
        lambda: df["a"].apply(identity),
        komira.UnsupportedOperation,
        f"UDF_CAPTURE_UNSUPPORTED: `{identity.__qualname__}` is a lambda. A UDF is a function defined at the top "
        "level of a .py module: move it to a module and import it",
    )
    refuses(
        lambda: df["a"].apply(mapped.plain_complex),
        komira.UnsupportedOperation,
        "UDF_RETURN_TYPE_UNMAPPABLE: the return hint `complex` of `plain_complex()` names no type komira/python "
        f"carries. Pass return_dtype= to udf; the carried types are {CARRIED} ({_HINT_MAP})",
    )


def test_apply_of_a_condition_or_a_stale_series_is_refused(df):
    other = df.copy()
    condition = df["a"].isin(other["a"])
    refuses(
        lambda: condition.apply(mapped.double),
        komira.UnsupportedOperation,
        "isin() with another Series is a semi join, which is a condition of df[...] and nothing else: "
        'filter with it alone, as df[df["k"].isin(other["k"])], and filter that frame by the other conditions',
    )
    copy = df.copy()
    stale = copy["a"]
    copy["b"] = copy["a"]
    refuses(
        lambda: stale.apply(mapped.double),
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
    print("series apply: {} tests".format(len(tests)))


if __name__ == "__main__":
    main(sys.argv[1:])
