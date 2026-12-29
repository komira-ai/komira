"""`Expr.map_elements` and `Expr.map_batches` of komira.pl
(komira/pl/_map.py) over a frame `komira.pl.scan_parquet` made, on the real
libkomira and CPython 3.13 (`pl_map_test`). Nothing here runs a UDF: the
engine runs the plans in the installed wheel's test
(test_pl_udf_installed.py). The functions are those of
fixtures/udfs/mapped.py, a real module, because capture reads a function's
source file. Checked:

- `map_elements` of a plain function is a `SCALAR` call whose null mode is
  polars' `skip_nulls`: `PROPAGATE` for True (the default), `MANUAL` for
  False; its type is the return hint, or `return_dtype` as a dtype name or a
  `pyarrow.DataType`; under polars' output name, the column's, it replaces
  the column in place in `with_columns`, `alias` names a new one, `select`
  takes it, and the call of an expression is a call on that expression;
- a `scalar` `komira.udf` is taken when `skip_nulls` agrees with its
  `null_mode`;
- `map_batches(f, is_elementwise=True)` of a plain function is a
  `MAP_BATCHES_COLUMN` call with the `MANUAL` null mode (the function sees
  the nulls, as polars' does), and a `map_batches_column` `komira.udf` keeps
  its own null mode;
- refused by exact message: `map_batches` without `is_elementwise=True`,
  `strategy="threading"`, `pass_name=True`, `returns_scalar=True` and
  `agg_list=True`; a strategy polars does not have; a flag that is not a
  bool; a `return_dtype` that is neither a name nor a pyarrow type, and one
  given with a `komira.udf`; a `komira.udf` whose null mode disagrees with
  `skip_nulls`, either way; a `komira.udf` of the other verb's kind, either
  way; a `row` and a `map_batches_frame` function; a value that is not a
  function; a function of two arguments; a lambda and a plain function with
  no return type (the capture's codes); the function of an aggregate.

    test_pl_map.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import os
import sys
import tempfile

import komira
import komira.pl as kpl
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


def the_ref(lf):
    from komira._plan import encode_plan

    refs = encode_plan(lf._plan, lf._sources).udfs
    assert len(refs) == 1, refs
    return refs[0]


def type_of(lf, column):
    return str(lf.collect_schema()[column])


def test_map_elements_of_a_plain_function_takes_skip_nulls_as_its_null_mode(lf):
    from komira.plan.v1 import plan_pb2 as pb

    out = lf.with_columns(kpl.col("a").map_elements(mapped.plain))
    assert out.columns == ["a", "b", "s"], out.columns
    assert type_of(out, "a") == "large_string", out.collect_schema()
    ref = the_ref(out)
    assert ref.code.entry == "fixtures.udfs.mapped:plain" and ref.kind == pb.SCALAR, ref
    assert ref.null_mode == pb.UDF_NULL_PROPAGATE, ref
    calls = lf.with_columns(kpl.col("a").map_elements(mapped.plain, skip_nulls=False).alias("t"))
    assert calls.columns == ["a", "b", "s", "t"], calls.columns
    assert the_ref(calls).null_mode == pb.UDF_NULL_MANUAL, the_ref(calls)


def test_return_dtype_is_a_name_or_a_pyarrow_type(lf):
    import pyarrow as pa

    named = lf.with_columns(kpl.col("a").map_elements(mapped.plain_no_return_hint, return_dtype="int64").alias("t"))
    assert type_of(named, "t") == "int64", named.collect_schema()
    typed = lf.with_columns(kpl.col("a").map_elements(mapped.plain_no_return_hint, return_dtype=pa.float64()).alias("t"))
    assert type_of(typed, "t") == "double", typed.collect_schema()
    hinted_over = lf.with_columns(kpl.col("a").map_elements(mapped.plain, return_dtype=pa.int64()).alias("t"))
    assert type_of(hinted_over, "t") == "int64", hinted_over.collect_schema()


def test_select_takes_a_call_and_a_call_of_an_expression_is_on_it(lf):
    from komira.plan.v1 import plan_pb2 as pb

    out = lf.select(kpl.col("b"), (kpl.col("a") + 1).map_elements(mapped.double).alias("t"))
    assert out.columns == ["b", "t"], out.columns
    assert type_of(out, "t") == "int64", out.collect_schema()
    assert the_ref(out).kind == pb.SCALAR


def test_a_scalar_komira_udf_is_taken_when_skip_nulls_agrees(lf):
    from komira.plan.v1 import plan_pb2 as pb

    ref = the_ref(lf.with_columns(kpl.col("a").map_elements(mapped.double)))
    assert ref.code.entry == "fixtures.udfs.mapped:double" and ref.null_mode == pb.UDF_NULL_PROPAGATE, ref
    ref = the_ref(lf.with_columns(kpl.col("a").map_elements(mapped.double_manual, skip_nulls=False)))
    assert ref.code.entry == "fixtures.udfs.mapped:double_manual" and ref.null_mode == pb.UDF_NULL_MANUAL, ref


def test_map_batches_is_a_batch_call_that_sees_the_nulls(lf):
    from komira.plan.v1 import plan_pb2 as pb

    out = lf.with_columns(
        kpl.col("a").map_batches(mapped.plain_no_return_hint, return_dtype="int64", is_elementwise=True).alias("t")
    )
    ref = the_ref(out)
    assert ref.code.entry == "fixtures.udfs.mapped:plain_no_return_hint", ref
    assert ref.kind == pb.MAP_BATCHES_COLUMN and ref.null_mode == pb.UDF_NULL_MANUAL, ref
    assert type_of(out, "t") == "int64", out.collect_schema()
    kept = the_ref(lf.with_columns(kpl.col("a").map_batches(mapped.shifted, is_elementwise=True)))
    assert kept.kind == pb.MAP_BATCHES_COLUMN and kept.null_mode == pb.UDF_NULL_PROPAGATE, kept


def test_map_batches_of_the_whole_column_is_refused(lf):
    refuses(
        lambda: kpl.col("a").map_batches(mapped.shifted),
        komira.UnsupportedOperation,
        "map_batches(f) without is_elementwise=True calls f once with the whole column in polars, and the engine "
        "calls f with the column in batches: pass is_elementwise=True when f maps each value on its own, where the "
        "answers are the same; a function of the whole column is not supported",
    )


def test_the_polars_options_of_groups_and_threads_are_refused(lf):
    groups = "it shapes a function of groups in group_by().agg(), which komira.pl does not run"
    a = kpl.col("a")
    refuses(
        lambda: a.map_elements(mapped.plain, pass_name=True),
        komira.UnsupportedOperation,
        f"map_elements(pass_name=True) is not supported: {groups}",
    )
    refuses(
        lambda: a.map_elements(mapped.plain, returns_scalar=True),
        komira.UnsupportedOperation,
        f"map_elements(returns_scalar=True) is not supported: {groups}",
    )
    refuses(
        lambda: a.map_batches(mapped.shifted, agg_list=True, is_elementwise=True),
        komira.UnsupportedOperation,
        f"map_batches(agg_list=True) is not supported: {groups}",
    )
    refuses(
        lambda: a.map_batches(mapped.shifted, returns_scalar=True, is_elementwise=True),
        komira.UnsupportedOperation,
        f"map_batches(returns_scalar=True) is not supported: {groups}",
    )
    refuses(
        lambda: a.map_elements(mapped.plain, strategy="threading"),
        komira.UnsupportedOperation,
        "map_elements(strategy='threading') is not supported: the engine calls the function in worker processes, "
        "not threads; leave strategy='thread_local'",
    )
    for strategy in ("process", None):
        refuses(
            lambda: a.map_elements(mapped.plain, strategy=strategy),
            ValueError,
            f"map_elements: strategy {strategy!r} is not supported; polars takes 'thread_local' or 'threading'",
        )


def test_a_flag_or_a_return_dtype_of_another_type_is_refused(lf):
    a = kpl.col("a")
    refuses(lambda: a.map_elements(mapped.plain, skip_nulls=1), TypeError, "map_elements: skip_nulls must be a bool, not int")
    refuses(
        lambda: a.map_batches(mapped.shifted, is_elementwise="yes"),
        TypeError,
        "map_batches: is_elementwise must be a bool, not str",
    )
    refuses(
        lambda: a.map_elements(mapped.plain_no_return_hint, return_dtype=int),
        TypeError,
        "map_elements: return_dtype is a dtype name or a pyarrow.DataType, not type",
    )


def test_a_komira_udf_must_agree_with_the_verb(lf):
    a = kpl.col("a")
    refuses(
        lambda: a.map_elements(mapped.double_manual),
        komira.UnsupportedOperation,
        "map_elements(f, skip_nulls=True) gives a null for a null without a call, and `double_manual()` is a "
        "komira.udf with null_mode='manual', which is called with None: pass skip_nulls=False, or declare it "
        "null_mode='propagate'",
    )
    refuses(
        lambda: a.map_elements(mapped.double, skip_nulls=False),
        komira.UnsupportedOperation,
        "map_elements(f, skip_nulls=False) calls f with None for a null, and `double()` is a komira.udf with "
        "null_mode='propagate', which gives a null without a call: pass skip_nulls=True, or declare it "
        "null_mode='manual'",
    )
    refuses(
        lambda: a.map_elements(mapped.double, return_dtype="int64"),
        komira.UnsupportedOperation,
        "map_elements(f, return_dtype=...) is for a plain function: `double()` is a komira.udf, which carries its "
        "return type; drop return_dtype=, or declare it with @komira.udf(return_dtype=...)",
    )
    refuses(
        lambda: a.map_elements(mapped.shifted),
        komira.UnsupportedOperation,
        "map_elements(f) calls f with one value, and `shifted()` is a map_batches_column function: give it to "
        "map_batches(f, is_elementwise=True)",
    )
    refuses(
        lambda: a.map_batches(mapped.double, is_elementwise=True),
        komira.UnsupportedOperation,
        "map_batches(f) calls f with one array, and `double()` is a scalar function: give it to map_elements(f)",
    )
    for fn, kind in ((mapped.row_a, "row"), (mapped.frame_a, "map_batches_frame")):
        refuses(
            lambda: a.map_elements(fn),
            komira.UnsupportedOperation,
            f"map_elements(f) calls f on the values of one expression, and `{fn.__name__}()` is a {kind} function, "
            "which reads columns of the frame: no verb runs a row or map_batches_frame function yet",
        )


def test_what_cannot_be_called_with_one_value_is_refused(lf):
    a = kpl.col("a")
    refuses(lambda: a.map_elements({1: 2}), TypeError, "map_elements takes a function, not a dict")
    refuses(
        lambda: a.map_elements(mapped.pair),
        TypeError,
        "map_elements(f) calls `pair(a: int, b: int) -> int` with one value, and it cannot be called with one argument",
    )
    refuses(
        lambda: a.map_batches(mapped.plain_pair, return_dtype="int64", is_elementwise=True),
        TypeError,
        "map_batches(f) calls `plain_pair(a, b)` with one array, and it cannot be called with one argument",
    )


def test_what_the_capture_cannot_take_is_refused_with_its_code(lf):
    from komira._ops._dtype import CARRIED

    identity = lambda x: x  # noqa: E731 (the refusal names the lambda)
    refuses(
        lambda: kpl.col("a").map_elements(identity, return_dtype="int64"),
        komira.UnsupportedOperation,
        f"UDF_CAPTURE_UNSUPPORTED: `{identity.__qualname__}` is a lambda. A UDF is a function defined at the top "
        "level of a .py module: move it to a module and import it",
    )
    refuses(
        lambda: kpl.col("a").map_elements(mapped.plain_no_return_hint),
        komira.UnsupportedOperation,
        "UDF_RETURN_TYPE_MISSING: `plain_no_return_hint()` has no return type. Annotate it "
        "(`def plain_no_return_hint(...) -> int`) or pass return_dtype= to udf (`@udf(return_dtype=\"int64\")`); "
        f"a lambda takes return_dtype=. The carried types are {CARRIED}",
    )


def test_the_function_of_an_aggregate_is_refused(lf):
    refuses(
        lambda: kpl.col("a").sum().map_elements(mapped.double),
        komira.UnsupportedOperation,
        "map_elements: 'a' is an aggregate, and a function of an aggregate's value is not supported; compute the "
        "aggregate into a column of a frame first, and give the function that column",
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
        lf = kpl.scan_parquet(path)
        for name, test in tests:
            try:
                test(lf)
            except AssertionError as e:
                FAILED.append(f"{name}: {e}")
    assert not FAILED, "{} of {} tests failed:\n".format(len(FAILED), len(tests)) + "\n".join(FAILED)
    print("pl map: {} tests".format(len(tests)))


if __name__ == "__main__":
    main(sys.argv[1:])
