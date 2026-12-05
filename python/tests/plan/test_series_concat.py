"""`+` of string Series and `Series.str.cat(others)` (komira/_series.py,
komira/_accessors.py, komira/_ops concat_null_propagating) with no libkomira: a
frame over a Parquet scan whose schema is made here, on a session stand-in.
Checked:

- `s + t` builds one CASE that is NULL when either side is NULL and otherwise
  the concat, typed string; `s + " " + t` is one CASE with three concat
  arguments, and `" " + s` puts the literal first and tests only the column;
- `+` of two numbers is still an arithmetic add, and a string meeting a
  non-string is a TypeError with its full message;
- `str.cat(other, sep=...)` builds the tree `+` builds with the separator
  between, over a Series or a list or tuple of them; with `na_rep` no operand
  is tested for NULL and each is replaced by `na_rep` where it is NULL;
- the refusals of `str.cat`: no `others`, an `others` of another kind, a
  Series of another frame, a wrong `join`, `sep` or `na_rep`, a non-string Series;
- `concat_null_propagating` over nodes, and `cat` is no longer a refused name.

    test_series_concat.py
"""

import os
import sys
import tempfile

from komira import _ops, _refusals
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import Arith, BoolOp, ColRef, Field, Lit, StringFnN, StringNull, Unary, When
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

PATH = os.path.join(tempfile.gettempdir(), "series_concat_test_input.parquet")
FIELDS = (("a", "int64"), ("n", "int32"), ("s", "string"), ("u", "string"), ("v", "string"))
S, U, V = ColRef("s"), ColRef("u"), ColRef("v")


class Stub:
    def _plan_stream(self, plan):
        raise AssertionError("a plan was run")

    def _plan_render(self, plan):
        raise AssertionError("a plan was rendered")


def frame(fields=FIELDS):
    schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in fields])
    sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
    scan = _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in fields))
    return DataFrame._new(Stub(), scan, sources)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def is_null(x):
    return Unary("is_null", x)


def null_or(*xs):
    out = is_null(xs[0])
    for x in xs[1:]:
        out = BoolOp("or", out, is_null(x))
    return out


def case(test, *args):
    return When(((test, StringNull()),), StringFnN("concat", tuple(args)))


def check(result, node, dtype="string"):
    assert result._node == node, (result._node, node)
    assert result.dtype == dtype, (result.dtype, dtype)


def test_a_sum_of_two_string_series_is_null_when_either_is_null_and_otherwise_the_concat():
    df = frame()
    check(df["s"] + df["u"], case(null_or(S, U), S, U))


def test_a_string_literal_between_two_columns_makes_one_case_of_three_concat_arguments():
    df = frame()
    check(df["s"] + " " + df["u"], case(null_or(S, U), S, Lit(" "), U))
    check(df["s"] + df["u"] + df["v"], case(null_or(S, U, V), S, U, V))


def test_a_literal_on_the_left_comes_first_and_gets_no_null_test():
    df = frame()
    check(" " + df["s"], case(is_null(S), Lit(" "), S))
    check(df["s"] + "!", case(is_null(S), S, Lit("!")))


def test_two_literals_around_a_column_test_only_the_column():
    df = frame()
    check("<" + df["s"] + ">", case(is_null(S), Lit("<"), S, Lit(">")))


def test_a_sum_of_two_numeric_series_is_still_an_arithmetic_add():
    df = frame()
    check(df["a"] + df["a"], Arith("add", ColRef("a"), ColRef("a")), "int64")
    check(df["a"] + 1, Arith("add", ColRef("a"), Lit(1)), "int64")


def test_a_string_series_meeting_a_non_string_is_a_type_error_with_the_types_named():
    df = frame()
    message = "+ of a string Series takes a string Series or a str literal, not {}"
    refuses(lambda: df["s"] + df["a"], TypeError, message.format("int64"))
    refuses(lambda: df["s"] + 1, TypeError, message.format("int64"))
    refuses(lambda: 1 + df["s"], TypeError, message.format("int64"))
    refuses(lambda: df["n"] + df["s"], TypeError, message.format("int32"))
    refuses(lambda: df["a"] + "x", TypeError, message.format("int64"))


def test_the_other_operators_of_a_string_series_are_unchanged():
    df = frame()
    check(df["s"] - df["u"], Arith("sub", S, U), "string")


def test_str_cat_with_a_separator_builds_the_sum_with_the_separator_between():
    df = frame()
    cat = df["s"].str.cat(df["u"], sep=" ")
    check(cat, case(null_or(S, U), S, Lit(" "), U))
    assert cat._node == (df["s"] + " " + df["u"])._node
    check(df["s"].str.cat(df["u"]), (df["s"] + df["u"])._node)


def test_str_cat_over_a_list_or_a_tuple_of_series_folds_left_to_right():
    df = frame()
    want = case(null_or(S, U, V), S, Lit("-"), U, Lit("-"), V)
    check(df["s"].str.cat([df["u"], df["v"]], sep="-"), want)
    check(df["s"].str.cat((df["u"], df["v"]), sep="-"), want)


def test_str_cat_with_na_rep_tests_no_operand_and_replaces_each_null():
    df = frame()

    def filled(x):
        return When(((is_null(x), Lit("?")),), x)

    check(df["s"].str.cat(df["u"], na_rep="?"), StringFnN("concat", (filled(S), filled(U))))
    check(
        df["s"].str.cat(df["u"], sep="-", na_rep="?"),
        StringFnN("concat", (filled(S), Lit("-"), filled(U))),
    )


def test_str_cat_accepts_every_join_of_pandas_since_a_same_frame_series_aligns_row_for_row():
    df = frame()
    want = (df["s"] + df["u"])._node
    for join in ("left", "right", "outer", "inner"):
        assert df["s"].str.cat(df["u"], join=join)._node == want, join


def test_str_cat_refusals_by_message():
    df = frame()
    other = frame()
    refuses(
        lambda: df["s"].str.cat(),
        UnsupportedOperation,
        "str.cat() without others joins the whole column into one string, which a Series of the same length "
        "cannot hold: pass others, a Series of the same frame",
    )
    kind = "str.cat(): others must be a Series of the same frame, or a list or tuple of them, not {}"
    refuses(lambda: df["s"].str.cat("x"), TypeError, kind.format("str"))
    refuses(lambda: df["s"].str.cat(["a", "b"]), TypeError, kind.format("str"))
    refuses(lambda: df["s"].str.cat(df), TypeError, kind.format("DataFrame"))
    refuses(lambda: df["s"].str.cat([]), ValueError, "str.cat(): others is an empty list")
    e = raised(lambda: df["s"].str.cat(other["u"]))
    assert type(e) is UnsupportedOperation and "belongs to another frame" in e.args[0], repr(e)
    refuses(
        lambda: df["s"].str.cat(df["u"], join="cross"),
        ValueError,
        "str.cat(): join must be 'left', 'right', 'outer' or 'inner', not 'cross'",
    )
    refuses(lambda: df["s"].str.cat(df["u"], sep=1), TypeError, "str.cat(): sep must be a str, not int")
    refuses(lambda: df["s"].str.cat(df["u"], na_rep=1), TypeError, "str.cat(): na_rep must be a str, not int")
    refuses(
        lambda: df["s"].str.cat(df["a"]),
        TypeError,
        "str.cat() takes string Series, not int64",
    )


def test_cat_is_a_defined_method_and_no_longer_a_refused_name():
    df = frame()
    assert "cat" not in _refusals.STRING
    assert "cat" in dir(df["s"].str)
    assert "split" in _refusals.STRING


def test_concat_null_propagating_over_nodes_flattens_and_skips_the_test_of_a_string_literal():
    inner = _ops.concat_null_propagating(S, Lit(" "))
    assert inner == case(is_null(S), S, Lit(" "))
    assert _ops.concat_null_propagating(inner, U) == case(null_or(S, U), S, Lit(" "), U)
    assert _ops.concat_null_propagating(U, inner) == case(null_or(U, S), U, S, Lit(" "))
    assert _ops.concat_null_propagating(Lit("a"), Lit("b")) == StringFnN("concat", (Lit("a"), Lit("b")))


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("series concat: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
