"""`where`, `mask`, `case_when`, `between`, `//` and `%` of a Series of the
pandas-shaped DataFrame (komira/_conditional.py, komira/_floor.py) with no
libkomira: a frame over a Parquet scan whose schema is made here. Checked:

- the node each verb builds, by equality with a hand-built tree: `where` is a
  CASE that keeps the value where the condition holds, `mask` one that puts
  `other` there, `case_when` one case per pair, each over the work type (int64
  for the integer types, float64 for the float types, string) and cast back to
  the Series' type; a condition is a comparison, a bool column read as
  `column = true`, or a function of the Series; `other` is None (a NULL of the
  work type), a literal converted to the work type, a Series of the frame or a
  function of the Series;
- `between` is two comparisons for each of the four `inclusive` values, each
  bound widened as a comparison is;
- `//` and `%` are the truncating quotient and remainder with the sign
  correction over integers (the divisor's sign read from a literal), floor
  and the float64 remainder over floats, cast back for a narrow type, and
  reflected with a literal on the left;
- the answer types, and the refusals by class and full message.

    test_series_conditional.py
"""

import os
import sys
import tempfile

from komira import _ops
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import Arith, BoolOp, Cast, ColRef, Compare, Field, Lit, MathFn, When
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "series_conditional_test_input.parquet")
FIELDS = (
    ("a", "int64"),
    ("b", "int64"),
    ("n", "int32"),
    ("x", "float64"),
    ("f", "float32"),
    ("s", "string"),
    ("ok", "bool"),
    ("d", "date32"),
)
SCAN = _ops.scan(PATH, "parquet", tuple(Field(name, dtype) for name, dtype in FIELDS))
LIMITS = "the plan's CASE gives int64, float64 and string values"


class Stub:
    def _plan_stream(self, plan, progress=None):
        raise AssertionError("a Series verb ran a query")


def frame():
    schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
    return DataFrame._new(Stub(), SCAN, {PATH: parquet_source(PATH, schema.SerializeToString())})


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


A_GT_1 = Compare("gt", ColRef("a"), Lit(1))
NULL_STRING = Cast(Lit(None), None, arrow="string")


# --- where and mask ---------------------------------------------------------------------------


def test_where_keeps_the_value_where_the_condition_holds_and_gives_other_elsewhere():
    df = frame()
    got = df["b"].where(df["a"] > 1, 0)
    assert got._node == When(((A_GT_1, ColRef("b")),), Lit(0))
    assert got.dtype == "int64"
    assert df["b"].where(df["a"] > 1)._node == When(((A_GT_1, ColRef("b")),), Lit(None))
    assert df["x"].where(df["a"] > 1, 1)._node == When(((A_GT_1, ColRef("x")),), Lit(1.0))
    assert df["x"].where(df["a"] > 1, 1.5).dtype == "float64"
    assert df["s"].where(df["a"] > 1, "z")._node == When(((A_GT_1, ColRef("s")),), Lit("z"))
    assert df["s"].where(df["a"] > 1)._node == When(((A_GT_1, ColRef("s")),), NULL_STRING)


def test_mask_puts_other_where_the_condition_holds():
    df = frame()
    got = df["b"].mask(df["a"] > 1, 0)
    assert got._node == When(((A_GT_1, Lit(0)),), ColRef("b"))
    assert df["b"].mask(df["a"] > 1)._node == When(((A_GT_1, Lit(None)),), ColRef("b"))
    assert df["s"].mask(df["a"] > 1)._node == When(((A_GT_1, NULL_STRING),), ColRef("s"))


def test_a_bool_column_is_a_condition_and_so_is_a_function_of_the_series():
    df = frame()
    assert df["b"].where(df["ok"], 0)._node == When(((Compare("eq", ColRef("ok"), Lit(True)), ColRef("b")),), Lit(0))
    assert df["b"].where(lambda s: s > 1, 0)._node == When(((Compare("gt", ColRef("b"), Lit(1)), ColRef("b")),), Lit(0))


def test_other_may_be_a_series_of_the_frame_or_a_function_of_the_series():
    df = frame()
    assert df["b"].where(df["a"] > 1, df["a"])._node == When(((A_GT_1, ColRef("b")),), ColRef("a"))
    assert df["b"].where(df["a"] > 1, df["n"])._node == When(((A_GT_1, ColRef("b")),), Cast(ColRef("n"), "int64"))
    assert df["x"].where(df["a"] > 1, df["a"])._node == When(((A_GT_1, ColRef("x")),), Cast(ColRef("a"), "float64"))
    assert df["b"].where(df["a"] > 1, lambda s: s + 1)._node == When(
        ((A_GT_1, ColRef("b")),), Arith("add", ColRef("b"), Lit(1))
    )


def test_a_narrow_type_is_computed_in_the_work_type_and_cast_back():
    df = frame()
    got = df["n"].where(df["a"] > 1, 0)
    assert got._node == Cast(When(((A_GT_1, Cast(ColRef("n"), "int64")),), Lit(0)), "int32")
    assert got.dtype == "int32"
    got = df["f"].mask(df["a"] > 1, 2)
    assert got._node == Cast(When(((A_GT_1, Lit(2.0)),), Cast(ColRef("f"), "float64")), "float32")
    assert got.dtype == "float32"


def test_a_whole_float_goes_into_an_int_column():
    df = frame()
    assert df["b"].where(df["a"] > 1, 3.0)._node == When(((A_GT_1, ColRef("b")),), Lit(3))


def test_where_refuses_a_type_the_case_cannot_give():
    df = frame()
    for column, dtype in (("ok", "bool"), ("d", "date32")):
        for verb in ("where", "mask"):
            refuses(
                lambda: getattr(df[column], verb)(df["a"] > 1),
                UnsupportedOperation,
                f"{verb}() of a column of type {dtype} is not supported yet: {LIMITS}",
            )


def test_where_refuses_a_replacement_of_another_kind_by_name():
    df = frame()
    cond = df["a"] > 1
    cases = (
        (df["b"], "z", "str", "int64"),
        (df["b"], 1.5, "float", "int64"),
        (df["b"], True, "bool", "int64"),
        (df["b"], 1 << 70, "int", "int64"),
        (df["n"], 1 << 40, "int", "int32"),
        (df["s"], 1, "int", "string"),
        (df["s"], 1.5, "float", "string"),
        (df["x"], "z", "str", "float64"),
        (df["b"], df["x"], "Series", "int64"),
        (df["s"], df["b"], "Series", "string"),
        (df["b"], [1], "list", "int64"),
    )
    for series, other, name, dtype in cases:
        refuses(lambda: series.where(cond, other), TypeError, f"where() cannot put a {name} into the {dtype} column")
        refuses(lambda: series.mask(cond, other), TypeError, f"mask() cannot put a {name} into the {dtype} column")


def test_where_refuses_a_condition_that_is_not_a_boolean_series():
    df = frame()
    refuses(
        lambda: df["b"].where(1, 0),
        TypeError,
        "where() takes a condition that is a boolean Series of the same frame, or a function that gives one, not a int",
    )
    refuses(lambda: df["b"].where(df["a"], 0), TypeError, "a condition must be a boolean Series, and this one is int64")


def test_where_and_mask_refuse_inplace_axis_and_level():
    df = frame()
    cond = df["a"] > 1
    for verb in ("where", "mask"):
        method = getattr(df["b"], verb)
        refuses(
            lambda: method(cond, 0, inplace=True),
            UnsupportedOperation,
            f"{verb}(inplace=True) changes the Series in place, and a komira Series is part of a plan: "
            f"assign the result, as df.assign(x=s.{verb}(cond))",
        )
        for name in ("axis", "level"):
            refuses(
                lambda: method(cond, 0, **{name: 1}),
                UnsupportedOperation,
                f"{verb}({name}=...) is not supported: a Series has one axis and no index levels",
            )
        assert method(cond, 0, axis=0)._node == method(cond, 0)._node


def test_a_series_of_another_frame_is_refused_as_an_operand_is():
    df = frame()
    other = frame()
    e = raised(lambda: df["b"].where(other["a"] > 1, 0))
    assert type(e) is UnsupportedOperation and e.args[0].startswith("this Series belongs to another frame")


# --- case_when --------------------------------------------------------------------------------


def test_case_when_is_one_case_per_pair_and_the_value_otherwise():
    df = frame()
    got = df["b"].case_when([(df["a"] > 1, 0), (df["ok"], df["a"])])
    assert got._node == When(
        ((A_GT_1, Lit(0)), (Compare("eq", ColRef("ok"), Lit(True)), ColRef("a"))),
        ColRef("b"),
    )
    assert got.dtype == "int64"
    narrow = df["n"].case_when([(df["a"] > 1, None)])
    assert narrow._node == Cast(When(((A_GT_1, Lit(None)),), Cast(ColRef("n"), "int64")), "int32")


def test_case_when_refuses_what_pandas_refuses_and_what_where_does():
    df = frame()
    cond = df["a"] > 1
    refuses(lambda: df["b"].case_when((cond, 0)), TypeError, f"The caselist argument should be a list; instead got {tuple}")
    refuses(
        lambda: df["b"].case_when([]),
        ValueError,
        "provide at least one boolean condition, with a corresponding replacement.",
    )
    refuses(lambda: df["b"].case_when([cond]), TypeError, f"Argument 0 must be a tuple; instead got {type(cond)}.")
    refuses(
        lambda: df["b"].case_when([(cond, 0), (cond, 0, 1)]),
        ValueError,
        "Argument 1 must have length 2; a condition and replacement; instead got length 3.",
    )
    refuses(
        lambda: df["ok"].case_when([(cond, True)]),
        UnsupportedOperation,
        f"case_when() of a column of type bool is not supported yet: {LIMITS}",
    )
    refuses(lambda: df["b"].case_when([(cond, "z")]), TypeError, "case_when() cannot put a str into the int64 column")


# --- between ----------------------------------------------------------------------------------


def test_between_is_two_comparisons_by_inclusive():
    df = frame()
    for inclusive, (low, high) in (
        ("both", ("ge", "le")),
        ("neither", ("gt", "lt")),
        ("left", ("ge", "lt")),
        ("right", ("gt", "le")),
    ):
        got = df["b"].between(1, 5, inclusive)
        assert got._node == BoolOp("and", Compare(low, ColRef("b"), Lit(1)), Compare(high, ColRef("b"), Lit(5)))
    assert df["b"].between(1, 5)._node == df["b"].between(1, 5, "both")._node
    assert df["b"].between(1, 5).dtype == "bool"


def test_between_widens_each_bound_as_a_comparison_does():
    df = frame()
    got = df["b"].between(df["n"], 2.5)
    assert got._node == BoolOp(
        "and",
        Compare("ge", ColRef("b"), Cast(ColRef("n"), "int64")),
        Compare("le", Cast(ColRef("b"), "float64"), Lit(2.5)),
    )
    assert df["n"].between(1, 5)._node == BoolOp(
        "and", Compare("ge", ColRef("n"), Cast(Lit(1), "int32")), Compare("le", ColRef("n"), Cast(Lit(5), "int32"))
    )


def test_between_refuses_another_inclusive():
    df = frame()
    for inclusive in ("none", "both ", None, True):
        refuses(
            lambda: df["b"].between(1, 5, inclusive),
            ValueError,
            "Inclusive has to be either string of 'both','left', 'right', or 'neither'.",
        )


# --- // and % ---------------------------------------------------------------------------------


def int_floor(a, b, step):
    """`a // b` over int64 operands where `step` is the sign test."""
    return Arith("sub", Arith("div", a, b), When(((step, Lit(1)),), Lit(0)))


def int_mod(a, b, step):
    return Arith("add", Arith("mod", a, b), When(((step, b),), Lit(0)))


def test_floor_division_by_a_literal_reads_the_divisors_sign_here():
    df = frame()
    b = ColRef("b")
    got = df["b"] // 2
    assert got._node == int_floor(b, Lit(2), Compare("lt", Arith("mod", b, Lit(2)), Lit(0)))
    assert got.dtype == "int64"
    got = df["b"] // -2
    assert got._node == int_floor(b, Lit(-2), Compare("gt", Arith("mod", b, Lit(-2)), Lit(0)))
    assert (df["b"] // 0)._node == Arith("div", b, Lit(0))
    assert (df["b"] % 0)._node == Arith("mod", b, Lit(0))


def test_an_int32_column_by_a_literal_computes_in_int64_and_reads_the_literals_sign():
    df = frame()
    n, two = Cast(ColRef("n"), "int64"), Lit(-2)
    got = df["n"] // -2
    assert got._node == Cast(int_floor(n, two, Compare("gt", Arith("mod", n, two), Lit(0))), "int32")
    assert got.dtype == "int32"
    got = df["n"] % -2
    assert got._node == Cast(int_mod(n, two, Compare("gt", Arith("mod", n, two), Lit(0))), "int32")


def test_floor_division_and_remainder_by_a_column_compare_the_signs():
    df = frame()
    a, b = ColRef("a"), ColRef("b")
    r = Arith("mod", a, b)
    differs = BoolOp(
        "or",
        BoolOp("and", Compare("lt", r, Lit(0)), Compare("gt", b, Lit(0))),
        BoolOp("and", Compare("gt", r, Lit(0)), Compare("lt", b, Lit(0))),
    )
    assert (df["a"] // df["b"])._node == int_floor(a, b, differs)
    assert (df["a"] % df["b"])._node == int_mod(a, b, differs)


def test_the_remainder_by_a_literal_adds_the_divisor_where_the_signs_differ():
    df = frame()
    b = ColRef("b")
    assert (df["b"] % 3)._node == int_mod(b, Lit(3), Compare("lt", Arith("mod", b, Lit(3)), Lit(0)))


def test_a_literal_on_the_left_is_a_reflected_operation():
    df = frame()
    b = ColRef("b")
    r = Arith("mod", Lit(7), b)
    differs = BoolOp(
        "or",
        BoolOp("and", Compare("lt", r, Lit(0)), Compare("gt", b, Lit(0))),
        BoolOp("and", Compare("gt", r, Lit(0)), Compare("lt", b, Lit(0))),
    )
    assert (7 // df["b"])._node == int_floor(Lit(7), b, differs)
    assert (7 % df["b"])._node == int_mod(Lit(7), b, differs)


def test_a_narrow_integer_is_computed_as_int64_and_cast_back():
    df = frame()
    n = Cast(ColRef("n"), "int64")
    got = df["n"] // 2
    assert got._node == Cast(int_floor(n, Lit(2), Compare("lt", Arith("mod", n, Lit(2)), Lit(0))), "int32")
    assert got.dtype == "int32"


def test_floats_divide_by_floor_and_the_remainder_is_a_less_b_times_the_floor():
    df = frame()
    x, two = ColRef("x"), Cast(Lit(2), "float64")
    floor = MathFn("floor", Arith("div", x, two))
    assert (df["x"] // 2)._node == floor
    assert (df["x"] % 2)._node == Arith("sub", x, Arith("mul", two, floor))
    assert (df["x"] // 2).dtype == "float64"
    both = df["b"] // df["x"]
    assert both._node == MathFn("floor", Arith("div", Cast(ColRef("b"), "float64"), x))
    narrow = df["f"] // 2
    assert narrow.dtype == "float32"
    assert narrow._node == Cast(
        MathFn("floor", Arith("div", Cast(ColRef("f"), "float64"), Cast(Lit(2), "float64"))), "float32"
    )


def test_floor_division_refuses_what_is_not_a_number():
    df = frame()
    refuses(lambda: df["s"] // 2, TypeError, "// needs numbers, and an operand is of type string")
    refuses(lambda: df["b"] % df["s"], TypeError, "% needs numbers, and an operand is of type string")
    refuses(lambda: df["b"] // True, TypeError, "// needs numbers, and an operand is of type bool")
    refuses(lambda: 2 % df["ok"], TypeError, "% needs numbers, and an operand is of type bool")


def test_the_verbs_run_nothing():
    df = frame()
    df["b"].where(df["a"] > 1, 0)
    df["b"].mask(df["a"] > 1, 0)
    df["b"].case_when([(df["a"] > 1, 0)])
    df["b"].between(1, 2)
    df["b"] // 2
    df["b"] % 2


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("series conditional: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
